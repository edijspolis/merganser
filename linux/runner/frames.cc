#include "frames.h"

#include <epoxy/gl.h>
#include <gdk/gdk.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

// On X11, Flutter copies each frame into memory, makes a texture of it, and
// has GTK draw that. As the texture has an alpha channel, GTK expects to see
// something through it, and first uploads the whole empty window behind it.
// That took more time than all the rest of the frame.
//
// This window never shows anything through, so its frames get a texture
// without alpha, and GTK leaves that out. Both reach OpenGL through epoxy,
// whose functions are variables; this one goes through here. If Flutter ever
// does it another way, nothing matches, and all is as it was.

static PFNGLTEXIMAGE2DPROC next;
static bool found = false;

static void EPOXY_CALLSPEC tex_image(GLenum target, GLint level, GLint inside,
                                     GLsizei width, GLsizei height,
                                     GLint border, GLenum format, GLenum type,
                                     const void* pixels) {
  // Only a frame comes with its pixels like this. GTK has them in another
  // order, and the textures that Flutter draws into have none yet.
  if (pixels != nullptr && inside == GL_RGBA && format == GL_RGBA &&
      type == GL_UNSIGNED_BYTE) {
    inside = GL_RGB;
  }
  if (found) {
    next(target, level, inside, width, height, border, format, type, pixels);
    return;
  }
  // The first call looks for the real function, puts it into the variable and
  // calls what is there, so for that long it can't be this one.
  epoxy_glTexImage2D = next;
  epoxy_glTexImage2D(target, level, inside, width, height, border, format, type,
                     pixels);
  next = epoxy_glTexImage2D;
  found = true;
  epoxy_glTexImage2D = tex_image;
}

void frames_are_opaque() {
#ifdef GDK_WINDOWING_X11
  if (next == nullptr && GDK_IS_X11_DISPLAY(gdk_display_get_default())) {
    next = epoxy_glTexImage2D;
    epoxy_glTexImage2D = tex_image;
  }
#endif
}
