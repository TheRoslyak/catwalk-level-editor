## Reads the map views back from the finished frame, overlays included.

import std/[os, strutils]
import silky, pixie, opengl, bumpy
import appstate, camera, render, project

proc shownViews*(a: App): seq[int] =
  for i in 0 .. 3:
    if a.views[i].rect.w >= 2: result.add i

proc viewName(a: App, vi: int): string =
  let name = ($a.views[vi].cam.kind).split(' ')[0]
  var same = 0
  for i in a.shownViews:
    if i <= vi and ($a.views[i].cam.kind).split(' ')[0] == name: inc same
  if same > 1: name & "-" & $same else: name

proc readView*(a: App, vi: int): Image =
  ## Only valid after the views were drawn, before the buffers swap
  ## (App.afterFrame).
  let b = a.views[vi].viewBody
  let s = a.sk.uiScale
  let (x, y, w, h) = ((b.x * s).int, (b.y * s).int, (b.w * s).int, (b.h * s).int)
  result = newImage(w, h)
  var pixels = newSeq[uint8](w * h * 4)
  glPixelStorei(GL_PACK_ALIGNMENT, 1)
  glReadPixels(x.GLint, (a.window.size.y - y - h).GLint, w.GLsizei, h.GLsizei, GL_RGBA,
               GL_UNSIGNED_BYTE, pixels[0].addr)
  # GL's rows run bottom to top; the views' alpha means nothing here.
  for row in 0 ..< h:
    let src = (h - 1 - row) * w * 4
    for col in 0 ..< w:
      let p = src + col * 4
      result.data[row * w + col] = rgbx(pixels[p], pixels[p + 1], pixels[p + 2], 255)

proc viewPaths*(a: App, views: seq[int], path: string): seq[string] =
  ## path for one view; path_3D.png, path_Top.png... for several.
  let (dir, name, ext) = path.splitFile
  let suffix = if ext.toLowerAscii == ".png": ext else: ".png"
  let stem = if ext.toLowerAscii == ".png": name else: name & ext
  for vi in views:
    result.add dir / (if views.len == 1: stem else: stem & "_" & a.viewName(vi)) & suffix

proc saveScreenshots*(a: App, path: string) =
  ## One PNG per shown view, as they're on screen.
  let views = a.shownViews
  if views.len == 0:
    a.say("No viewport to take a screenshot of", true)
    return
  let paths = a.viewPaths(views, path)
  try:
    createDir(path.parentDir)
    for i, vi in views: a.readView(vi).writeFile(paths[i])
    a.say(if paths.len == 1: "Saved " & paths[0]
          else: "Saved " & $paths.len & " screenshots in " & path.parentDir)
  except CatchableError as e:
    a.say("Could not save the screenshot: " & e.msg, true)

proc takePhoto*(a: App, vi: int) =
  ## Take Photo: the 3D view vi drawn again offscreen as the game draws the level
  ## (Dynamic Light, without the grid, selection, gizmos, editor-only faces or
  ## compass), at its size on screen, saved as the project's preview.png for
  ## Arklite. Run in App.afterFrame (the GL context, the frame's live colors and
  ## particles).
  if a.proj == nil or vi notin a.shownViews or a.views[vi].cam.kind != vk3D:
    a.say("Take Photo needs a 3D view", true)
    return
  let b = a.views[vi].viewBody
  let s = a.sk.uiScale
  let (w, h) = (int32(b.w * s), int32(b.h * s))
  var prev: GLint
  glGetIntegerv(GL_FRAMEBUFFER_BINDING, prev.addr)
  var fbo, color, depth: GLuint
  glGenFramebuffers(1, fbo.addr)
  glGenRenderbuffers(1, color.addr)
  glGenRenderbuffers(1, depth.addr)
  glBindRenderbuffer(GL_RENDERBUFFER, color)
  glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, w, h)
  glBindRenderbuffer(GL_RENDERBUFFER, depth)
  glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH_COMPONENT24, w, h)
  glBindRenderbuffer(GL_RENDERBUFFER, 0)
  glBindFramebuffer(GL_FRAMEBUFFER, fbo)
  glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, color)
  glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, depth)
  var img: Image
  if glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE:
    var opts = a.opts
    opts.mode = rmDynamicLight
    opts.rooms = false
    opts.markers = false
    a.rend.photo = true
    a.rend.drawView(a.views[vi].cam, 0, 0, w, h, h, View3DBackground, opts)
    a.rend.photo = false
    var pixels = newSeq[uint8](w * h * 4)
    glPixelStorei(GL_PACK_ALIGNMENT, 1)
    glReadPixels(0, 0, w.GLsizei, h.GLsizei, GL_RGBA, GL_UNSIGNED_BYTE, pixels[0].addr)
    img = newImage(w, h)
    for row in 0 ..< h:
      let src = (h - 1 - row) * w * 4
      for col in 0 ..< w:
        let p = src + col * 4
        img.data[row * w + col] = rgbx(pixels[p], pixels[p + 1], pixels[p + 2], 255)
  glBindFramebuffer(GL_FRAMEBUFFER, prev.GLuint)
  glDeleteFramebuffers(1, fbo.addr)
  glDeleteRenderbuffers(1, color.addr)
  glDeleteRenderbuffers(1, depth.addr)
  endViews(a.window.size.x, a.window.size.y)
  if img == nil:
    a.say("Could not take the photo: no offscreen buffer", true)
    return
  let path = a.proj.photoPath
  try:
    img.writeFile(path)
    a.say("Saved the photo as " & path & ". Build puts it next to the level for Arklite's Join page")
  except CatchableError as e:
    a.say("Could not save the photo: " & e.msg, true)
