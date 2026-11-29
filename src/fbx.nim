## Binary FBX files as a tree of elements, the way Blender's importer reads
## them (scripts/addons_core/io_scene_fbx/parse_fbx.py was the reference for
## the layout; this is Catwalk's own code). modelimport.readFbx makes a model
## of the tree.
##
## Layout: the 23-byte magic, a uint32 version, then elements until one whose
## end offset is 0. An element is (end offset, property count, property bytes,
## name length, name, properties, children, a block of zeroes when it has
## children). Offsets and counts are uint32 before version 7500, uint64 since.
## Arrays may be zlib-compressed. ASCII FBX isn't read (nor by Blender).

import std/[strutils]
import zippy

# Hot loops: no stack or line traces (as lighting.nim; config.nims turns them on).
{.push stackTrace: off, lineTrace: off.}

const FbxMagic = "Kaydara FBX Binary  \x00\x1a\x00"

type
  FbxProp* = object
    code*: char                  ## The type letter: Y C I L F D B Z, S R, i l f d b c.
    i*: int64                    ## Integer and bool scalars.
    f*: float64                  ## Float scalars.
    s*: string                   ## S and R.
    nums*: seq[float64]          ## f and d arrays.
    ints*: seq[int64]            ## i, l, b and c arrays.

  FbxElem* = ref object
    id*: string
    props*: seq[FbxProp]
    elems*: seq[FbxElem]

  FbxFile* = object
    version*: int
    root*: FbxElem

  Reader = object
    data: string
    pos: int
    wide: bool                   ## Version 7500 and later: 64-bit offsets.

proc fail(msg: string) {.noreturn.} = raise newException(ValueError, msg)

proc need(r: Reader, n: int) =
  if n < 0 or r.pos + n > r.data.len: fail("the FBX file is cut short")

proc get[T](r: var Reader): T =
  r.need(sizeof(T))
  copyMem(result.addr, r.data[r.pos].unsafeAddr, sizeof(T))
  r.pos += sizeof(T)

proc bytes(r: var Reader, n: int): string =
  r.need(n)
  result = r.data[r.pos ..< r.pos + n]
  r.pos += n

proc uword(r: var Reader): int64 =
  if r.wide: int64(get[uint64](r)) else: int64(get[uint32](r))

proc readArray(r: var Reader, code: char): FbxProp =
  result.code = code
  let count = int(get[uint32](r))
  let encoding = get[uint32](r)
  let size = int(get[uint32](r))
  let stride = case code
    of 'd', 'l': 8
    of 'f', 'i': 4
    else: 1
  var raw = r.bytes(size)
  if encoding == 1:
    try: raw = uncompress(raw.cstring, raw.len, dfZlib)
    except ZippyError as e: fail("a compressed array can't be read (" & e.msg & ")")
  elif encoding != 0: fail("an array has an unknown encoding " & $encoding)
  if raw.len < count * stride: fail("an array is shorter than it says")
  case code
  of 'd':
    result.nums.setLen count
    if count > 0: copyMem(result.nums[0].addr, raw[0].addr, count * 8)
  of 'f':
    result.nums.setLen count
    for k in 0 ..< count:
      var x: float32
      copyMem(x.addr, raw[k * 4].addr, 4)
      result.nums[k] = x
  of 'l':
    result.ints.setLen count
    if count > 0: copyMem(result.ints[0].addr, raw[0].addr, count * 8)
  of 'i':
    result.ints.setLen count
    for k in 0 ..< count:
      var x: int32
      copyMem(x.addr, raw[k * 4].addr, 4)
      result.ints[k] = x
  else:
    result.ints.setLen count
    for k in 0 ..< count: result.ints[k] = int64(uint8(raw[k]))

proc readProp(r: var Reader): FbxProp =
  let code = get[char](r)
  result.code = code
  case code
  of 'Y': result.i = get[int16](r)
  of 'C', 'B': result.i = int64(get[uint8](r))
  of 'Z': result.i = get[int8](r)
  of 'I': result.i = get[int32](r)
  of 'L': result.i = get[int64](r)
  of 'F': result.f = get[float32](r)
  of 'D': result.f = get[float64](r)
  of 'S', 'R': result.s = r.bytes(int(get[uint32](r)))
  of 'f', 'd', 'l', 'i', 'b', 'c': result = r.readArray(code)
  else: fail("a property has an unknown type '" & $code & "'")

proc readElem(r: var Reader, depth: int): FbxElem =
  ## nil at the zero record that ends a list.
  if depth > 64: fail("its elements nest too deep")
  let endOff = r.uword
  let count = r.uword
  discard r.uword              # Bytes of the property list.
  let nameLen = int(get[uint8](r))
  let name = r.bytes(nameLen)
  if endOff == 0 and count == 0 and nameLen == 0: return nil
  if endOff < r.pos or endOff > r.data.len: fail("an element ends outside the file")
  if count > r.data.len: fail("an element says it has more properties than the file holds")
  result = FbxElem(id: name)
  for _ in 0 ..< count: result.props.add r.readProp
  let sentinel = if r.wide: 25 else: 13
  if r.pos < endOff:
    while r.pos < endOff - sentinel:
      let e = r.readElem(depth + 1)
      if e == nil: fail("a list of elements ends early")
      result.elems.add e
    let z = r.bytes(sentinel)
    for ch in z:
      if ch != '\0': fail("a list of elements doesn't end where it says")
  if r.pos != endOff: fail("an element doesn't end where it says")

proc isFbx*(data: string): bool = data.startsWith(FbxMagic)

proc parseFbx*(data: string): FbxFile =
  if not data.isFbx:
    if data.startsWith("; FBX") or data.contains("FBXHeaderExtension:"):
      fail("it's an ASCII FBX file: Catwalk reads binary FBX (export it as binary)")
    fail("it isn't an FBX file")
  var r = Reader(data: data, pos: FbxMagic.len)
  result.version = int(get[uint32](r))
  if result.version < 7100:
    fail("it's FBX version " & $result.version & ": Catwalk reads 7100 (FBX 2010) and later, as Blender does")
  r.wide = result.version >= 7500
  result.root = FbxElem()
  while r.pos < r.data.len:
    let e = r.readElem(0)
    if e == nil: break
    result.root.elems.add e

proc readFbxFile*(path: string): FbxFile = parseFbx(readFile(path))

# --- looking things up ----------------------------------------------------------------------------

proc child*(e: FbxElem, id: string): FbxElem =
  if e == nil: return nil
  for c in e.elems:
    if c.id == id: return c

iterator children*(e: FbxElem, id: string): FbxElem =
  if e != nil:
    for c in e.elems:
      if c.id == id: yield c

proc asNum*(p: FbxProp): float64 =
  case p.code
  of 'F', 'D': p.f
  else: p.i.float64
proc asInt*(p: FbxProp): int64 =
  case p.code
  of 'F', 'D': int64(p.f)
  else: p.i

proc first*(e: FbxElem): FbxProp =
  ## The element's first property (an empty one when it has none).
  if e != nil and e.props.len > 0: e.props[0] else: FbxProp()

proc firstString*(e: FbxElem, id: string): string =
  let c = e.child(id)
  if c != nil and c.props.len > 0 and c.props[0].code in {'S', 'R'}: c.props[0].s else: ""

proc nameAndClass*(e: FbxElem): (string, string) =
  ## An object's "name\0\1Class" (its second property).
  if e.props.len < 2: return ("", "")
  let s = e.props[1].s
  let k = s.find("\x00\x01")
  if k < 0: (s, "") else: (s[0 ..< k], s[k + 2 .. ^1])

proc uid*(e: FbxElem): int64 =
  if e.props.len > 0: e.props[0].asInt else: 0

proc subclass*(e: FbxElem): string =
  ## An object's third property: "Mesh", "Null", "Camera"...
  if e.props.len > 2: e.props[2].s else: ""

type FbxProps* = seq[FbxElem]
  ## Properties70 blocks to look in, in order: the object's, then its template's.

proc findP(ps: FbxProps, name: string): FbxElem =
  for blk in ps:
    for p in blk.children("P"):
      if p.props.len > 0 and p.props[0].s == name:
        # 'U' marks a user property; those don't stand for the built-in ones.
        if p.props.len > 3 and 'U' in p.props[3].s: continue
        return p

proc propNum*(ps: FbxProps, name: string, default: float64): float64 =
  let p = findP(ps, name)
  if p == nil or p.props.len < 5: default else: p.props[4].asNum

proc propInt*(ps: FbxProps, name: string, default: int64): int64 =
  let p = findP(ps, name)
  if p == nil or p.props.len < 5: default else: p.props[4].asInt

proc propVec*(ps: FbxProps, name: string, default: array[3, float64]): array[3, float64] =
  let p = findP(ps, name)
  if p == nil or p.props.len < 7: return default
  for k in 0 .. 2: result[k] = p.props[4 + k].asNum

{.pop.}
