// This file is a part of media_kit
// (https://github.com/media-kit/media-kit).
//
// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
// All rights reserved.
// Use of this source code is governed by MIT license that can be found in the
// LICENSE file.

#include "include/media_kit_video/texture_gl.h"
#include "include/media_kit_video/isolated_egl.h"

#include <epoxy/gl.h>
#include <epoxy/egl.h>

// EGLImage extension function pointers
typedef EGLImageKHR (*PFNEGLCREATEIMAGEKHRPROC)(EGLDisplay dpy, EGLContext ctx, EGLenum target, EGLClientBuffer buffer, const EGLint *attrib_list);
typedef EGLBoolean (*PFNEGLDESTROYIMAGEKHRPROC)(EGLDisplay dpy, EGLImageKHR image);
typedef void (*PFNGLEGLIMAGETARGETTEXTURE2DOESPROC)(GLenum target, GLeglImageOES image);

// Define the extension functions
#ifndef eglCreateImageKHR
static PFNEGLCREATEIMAGEKHRPROC eglCreateImageKHR = NULL;
#endif
#ifndef eglDestroyImageKHR
static PFNEGLDESTROYIMAGEKHRPROC eglDestroyImageKHR = NULL;
#endif
#ifndef glEGLImageTargetTexture2DOES
static PFNGLEGLIMAGETARGETTEXTURE2DOESPROC glEGLImageTargetTexture2DOES = NULL;
#endif

static void init_egl_image_extensions() {
  static gboolean initialized = FALSE;
  if (!initialized) {
    eglCreateImageKHR = (PFNEGLCREATEIMAGEKHRPROC)eglGetProcAddress("eglCreateImageKHR");
    eglDestroyImageKHR = (PFNEGLDESTROYIMAGEKHRPROC)eglGetProcAddress("eglDestroyImageKHR");
    glEGLImageTargetTexture2DOES = (PFNGLEGLIMAGETARGETTEXTURE2DOESPROC)eglGetProcAddress("glEGLImageTargetTexture2DOES");
    initialized = TRUE;
  }
}

// Flutter's texture names are made in Flutter's context on the raster thread,
// while an output is mostly disposed of on the platform thread, where another
// context is current (GDK's). A name is deleted in the context that made it: at
// once when that one is current, else at the next populate of a texture in it,
// so that neither another context's texture nor the frame the name holds
// through its EGLImage is lost.
typedef struct {
  EGLContext context;
  guint32 name;
} TextureGLPendingName;

static GMutex texture_gl_pending_mutex;
static GArray* texture_gl_pending_names = NULL;

static void texture_gl_delete_name(EGLContext context, guint32 name) {
  if (name == 0) {
    return;
  }
  if (context == EGL_NO_CONTEXT || eglGetCurrentContext() == context) {
    glDeleteTextures(1, &name);
    return;
  }
  g_mutex_lock(&texture_gl_pending_mutex);
  if (texture_gl_pending_names == NULL) {
    texture_gl_pending_names =
        g_array_new(FALSE, FALSE, sizeof(TextureGLPendingName));
  }
  TextureGLPendingName pending{context, name};
  g_array_append_val(texture_gl_pending_names, pending);
  g_mutex_unlock(&texture_gl_pending_mutex);
}

static void texture_gl_delete_pending_names() {
  EGLContext current = eglGetCurrentContext();
  g_mutex_lock(&texture_gl_pending_mutex);
  if (texture_gl_pending_names != NULL) {
    for (guint i = 0; i < texture_gl_pending_names->len;) {
      TextureGLPendingName* pending =
          &g_array_index(texture_gl_pending_names, TextureGLPendingName, i);
      if (pending->context == current) {
        glDeleteTextures(1, &pending->name);
        g_array_remove_index_fast(texture_gl_pending_names, i);
      } else {
        i++;
      }
    }
  }
  g_mutex_unlock(&texture_gl_pending_mutex);
}

// BeamDisc: mpv draws on a thread of its own, into one of three textures, and
// Flutter is given a picture once the graphics chip has finished it and it is
// due. Drawn on Flutter's raster thread, a picture that took the chip long
// (Settings > Picture > Best) reached the screen a refresh late, others in
// time: a quarter of a film's pictures stayed for too long or too short, with
// none counted as dropped.
typedef struct {
  // Render thread
  guint32 fbo;
  guint32 texture;
  EGLImageKHR image;  // Shares |texture| with Flutter's context
  gint32 width;
  gint32 height;
  guint32 serial;     // Which |image| this is
  // Raster thread
  guint32 name;       // Flutter's texture of |image|
  guint32 name_serial;
} TextureGLBuffer;

#define TEXTURE_GL_BUFFERS 3
// How long before a picture is due Flutter gets it: about what it then takes
// to reach the screen.
#define TEXTURE_GL_LEAD_NS (G_GINT64_CONSTANT(25) * 1000000)
// To spare between a picture's drawing and that
#define TEXTURE_GL_SPARE_NS (G_GINT64_CONSTANT(4) * 1000000)
// Pixels in a strip, and the most strips a draw is cut into
#define TEXTURE_GL_STRIP (64 * 1024)
#define TEXTURE_GL_MAX_STRIPS 30
// Never hold a picture longer than this, whatever its time says
#define TEXTURE_GL_MAX_WAIT_NS (G_GINT64_CONSTANT(100) * 1000000)

struct _TextureGL {
  FlTextureGL parent_instance;
  TextureGLBuffer buffers[TEXTURE_GL_BUFFERS];
  EGLContext name_context;  // The EGL context the names were made in
  guint32 empty_name;       // 1x1, before the first picture
  gint32 shown_width;       // The size Flutter was last told
  gint32 shown_height;
  guint32 next_serial;
  // Guarded by |mutex|
  GMutex mutex;
  GCond cond;
  int front;       // Flutter's
  int ready;       // The newest finished one, or a used one (|fresh| FALSE)
  int back;        // The render thread's
  gboolean fresh;
  gboolean wanted;
  gboolean stop;
  GThread* thread;
  VideoOutput* video_output;
};

G_DEFINE_TYPE(TextureGL, texture_gl, fl_texture_gl_get_type())

static void texture_gl_init(TextureGL* self) {
  for (int i = 0; i < TEXTURE_GL_BUFFERS; i++) {
    self->buffers[i] = TextureGLBuffer{};
    self->buffers[i].image = EGL_NO_IMAGE_KHR;
  }
  self->name_context = EGL_NO_CONTEXT;
  self->empty_name = 0;
  self->shown_width = 1;
  self->shown_height = 1;
  self->next_serial = 1;
  self->front = 0;
  self->ready = 1;
  self->back = 2;
  self->fresh = FALSE;
  self->wanted = FALSE;
  self->stop = FALSE;
  self->thread = NULL;
  self->video_output = NULL;
  g_mutex_init(&self->mutex);
  g_cond_init(&self->cond);
}

static void texture_gl_free_buffer(EGLDisplay display, TextureGLBuffer* b) {
  if (b->image != EGL_NO_IMAGE_KHR) {
    eglDestroyImageKHR(display, b->image);
    b->image = EGL_NO_IMAGE_KHR;
  }
  if (b->texture != 0) {
    glDeleteTextures(1, &b->texture);
    b->texture = 0;
  }
  if (b->fbo != 0) {
    glDeleteFramebuffers(1, &b->fbo);
    b->fbo = 0;
  }
  b->width = b->height = 0;
}

static void texture_gl_make_buffer(TextureGL* self,
                                   EGLDisplay display,
                                   EGLContext context,
                                   TextureGLBuffer* b,
                                   gint32 width,
                                   gint32 height) {
  texture_gl_free_buffer(display, b);
  glGenFramebuffers(1, &b->fbo);
  glBindFramebuffer(GL_FRAMEBUFFER, b->fbo);
  glGenTextures(1, &b->texture);
  glBindTexture(GL_TEXTURE_2D, b->texture);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, width, height, 0, GL_RGBA,
               GL_UNSIGNED_BYTE, NULL);
  glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D,
                         b->texture, 0);
  EGLint attributes[] = {EGL_NONE};
  b->image = eglCreateImageKHR(display, context, EGL_GL_TEXTURE_2D_KHR,
                               (EGLClientBuffer)(guintptr)b->texture,
                               attributes);
  glBindFramebuffer(GL_FRAMEBUFFER, 0);
  glBindTexture(GL_TEXTURE_2D, 0);
  b->width = width;
  b->height = height;
  b->serial = self->next_serial++;
}

// The graphics chip can't put a draw aside for a more urgent one. The scalers
// of Settings > Picture > Best keep a small one busy for several milliseconds
// a draw, and the desktop, waiting behind them, missed refreshes. So each large
// draw is given to it in strips. The kernel takes work in the order it came, so
// only two strips are handed over at a time: the desktop's turn can come after
// any of them.
static thread_local GLsync texture_gl_strips[2] = {NULL, NULL};
static thread_local gboolean texture_gl_fences = FALSE;

void texture_gl_draw_arrays(guint32 mode, gint32 first, gint32 count) {
  GLint box[4] = {0, 0, 0, 0};
  gboolean scissor = glIsEnabled(GL_SCISSOR_TEST);
  glGetIntegerv(scissor ? GL_SCISSOR_BOX : GL_VIEWPORT, box);
  gint64 area = (gint64)box[2] * box[3];
  int strips = (int)CLAMP(area / TEXTURE_GL_STRIP, 1, TEXTURE_GL_MAX_STRIPS);
  if (strips == 1 || !texture_gl_fences) {
    glDrawArrays(mode, first, count);
    return;
  }
  if (!scissor) {
    glEnable(GL_SCISSOR_TEST);
  }
  for (int i = 0; i < strips; i++) {
    GLint from = (GLint)((gint64)box[3] * i / strips);
    GLint to = (GLint)((gint64)box[3] * (i + 1) / strips);
    glScissor(box[0], box[1] + from, box[2], to - from);
    glDrawArrays(mode, first, count);
    GLsync before = texture_gl_strips[0];
    texture_gl_strips[0] = texture_gl_strips[1];
    texture_gl_strips[1] = glFenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0);
    glFlush();
    if (before != NULL) {
      glClientWaitSync(before, 0, G_GUINT64_CONSTANT(100000000));
      glDeleteSync(before);
    }
  }
  glScissor(box[0], box[1], box[2], box[3]);
  if (!scissor) {
    glDisable(GL_SCISSOR_TEST);
  }
}

// Until the graphics chip has finished what this context gave it
static void texture_gl_wait_finished() {
  for (int i = 0; i < 2; i++) {
    if (texture_gl_strips[i] != NULL) {
      glDeleteSync(texture_gl_strips[i]);
      texture_gl_strips[i] = NULL;
    }
  }
  GLsync fence = texture_gl_fences
                     ? glFenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0)
                     : NULL;
  if (fence == NULL) {
    glFinish();
    return;
  }
  glClientWaitSync(fence, GL_SYNC_FLUSH_COMMANDS_BIT,
                   G_GUINT64_CONSTANT(500000000));
  glDeleteSync(fence);
}

// Waits until |time| (mpv's clock), if a new picture is still that far off.
// |mutex| is held.
static void texture_gl_wait_until(TextureGL* self,
                                  mpv_handle* handle,
                                  gint64 time) {
  gint64 wait = time - mpv_get_time_ns(handle);
  if (wait <= 0) {
    return;
  }
  gint64 until =
      g_get_monotonic_time() + MIN(wait, TEXTURE_GL_MAX_WAIT_NS) / 1000;
  while (!self->stop && g_cond_wait_until(&self->cond, &self->mutex, until)) {
  }
}

static gpointer texture_gl_render_thread(gpointer data) {
  TextureGL* self = (TextureGL*)data;
  VideoOutput* video_output = self->video_output;
  EGLDisplay display = video_output_get_egl_display(video_output);
  EGLContext context = video_output_get_egl_context(video_output);
  mpv_render_context* render_context =
      video_output_get_render_context(video_output);
  mpv_handle* handle = video_output_get_handle(video_output);
  eglBindAPI(EGL_OPENGL_ES_API);
  if (!eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, context)) {
    g_printerr("media_kit: TextureGL: no EGL context for drawing: 0x%x\n",
               eglGetError());
    return NULL;
  }
  texture_gl_fences = epoxy_gl_version() >= 30;
  // The picture size a redraw was last asked for (see below)
  gint32 recheck_width = 0, recheck_height = 0;
  // How long a picture takes to draw
  gint64 cost = 0;

  g_mutex_lock(&self->mutex);
  while (!self->stop) {
    if (!self->wanted) {
      g_cond_wait(&self->cond, &self->mutex);
      continue;
    }
    self->wanted = FALSE;
    TextureGLBuffer* b = &self->buffers[self->back];
    g_mutex_unlock(&self->mutex);

    gint32 width = (gint32)video_output_get_width(video_output);
    gint32 height = (gint32)video_output_get_height(video_output);
    gboolean drawn = FALSE;
    gint64 due = 0;
    if (width > 0 && height > 0) {
      if (b->width != width || b->height != height) {
        texture_gl_make_buffer(self, display, context, b, width, height);
      }
      mpv_render_frame_info info{0, 0};
      mpv_render_context_get_info(
          render_context,
          mpv_render_param{MPV_RENDER_PARAM_NEXT_FRAME_INFO, &info});
      // A redraw (paused, a new size) is shown at once
      if ((info.flags & MPV_RENDER_FRAME_INFO_PRESENT) &&
          !(info.flags & MPV_RENDER_FRAME_INFO_REDRAW)) {
        due = info.target_time;
        // As late as it can be: the graphics chip does one thing at a time,
        // and right after the last picture was handed over it's Flutter's and
        // the desktop's turn to put that one on the screen.
        g_mutex_lock(&self->mutex);
        texture_gl_wait_until(self, handle,
                              due - TEXTURE_GL_LEAD_NS - cost -
                                  TEXTURE_GL_SPARE_NS);
        gboolean stop = self->stop;
        g_mutex_unlock(&self->mutex);
        if (stop) {
          g_mutex_lock(&self->mutex);
          break;
        }
      }
      gint64 start = mpv_get_time_ns(handle);
      glBindFramebuffer(GL_FRAMEBUFFER, b->fbo);
      mpv_opengl_fbo fbo{(gint32)b->fbo, width, height, 0};
      int flip_y = 0;
      int block_for_target_time = 0;
      mpv_render_param params[] = {
          {MPV_RENDER_PARAM_OPENGL_FBO, &fbo},
          {MPV_RENDER_PARAM_FLIP_Y, &flip_y},
          {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block_for_target_time},
          {MPV_RENDER_PARAM_INVALID, NULL},
      };
      mpv_render_context_render(render_context, params);
      glBindFramebuffer(GL_FRAMEBUFFER, 0);
      texture_gl_wait_finished();
      // The longest of late: a picture that takes longer raises it at once
      cost = MAX(mpv_get_time_ns(handle) - start, cost - cost / 32);
      drawn = TRUE;
    }

    g_mutex_lock(&self->mutex);
    if (!drawn) {
      continue;
    }
    if (due > 0) {
      texture_gl_wait_until(self, handle, due - TEXTURE_GL_LEAD_NS);
    }
    if (self->stop) {
      break;
    }
    int finished = self->back;
    self->back = self->ready;
    self->ready = finished;
    self->fresh = TRUE;
    g_mutex_unlock(&self->mutex);
    video_output_mark_frame(video_output);

    // mpv can report a new picture size just after this frame was drawn at
    // the old one. A moving picture puts that right with its next frame; a
    // still one (a disc's menu) has none, so a 4:3 menu after a 16:9 film
    // stayed in the film's texture, shrunk inside black bars. Check again,
    // and if the size is now wrong draw once more: once per change.
    gint32 now_width = (gint32)video_output_get_width(video_output);
    gint32 now_height = (gint32)video_output_get_height(video_output);
    gboolean again = FALSE;
    if (now_width > 0 && now_height > 0 &&
        (now_width != width || now_height != height)) {
      again = now_width != recheck_width || now_height != recheck_height;
      recheck_width = now_width;
      recheck_height = now_height;
    } else {
      recheck_width = recheck_height = 0;
    }
    g_mutex_lock(&self->mutex);
    self->wanted |= again;
  }
  g_mutex_unlock(&self->mutex);
  eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
  eglReleaseThread();
  return NULL;
}

void texture_gl_start(TextureGL* self) {
  if (self->thread == NULL) {
    self->thread =
        g_thread_new("mpv-render", texture_gl_render_thread, self);
  }
}

void texture_gl_stop(TextureGL* self) {
  if (self->thread == NULL) {
    return;
  }
  g_mutex_lock(&self->mutex);
  self->stop = TRUE;
  g_cond_signal(&self->cond);
  g_mutex_unlock(&self->mutex);
  g_thread_join(self->thread);
  self->thread = NULL;
}

void texture_gl_draw(TextureGL* self) {
  g_mutex_lock(&self->mutex);
  self->wanted = TRUE;
  g_cond_signal(&self->cond);
  g_mutex_unlock(&self->mutex);
}

static void texture_gl_dispose(GObject* object) {
  TextureGL* self = TEXTURE_GL(object);
  VideoOutput* video_output = self->video_output;
  texture_gl_stop(self);

  // Flutter's textures (in Flutter's context)
  texture_gl_delete_name(self->name_context, self->empty_name);
  self->empty_name = 0;
  for (int i = 0; i < TEXTURE_GL_BUFFERS; i++) {
    texture_gl_delete_name(self->name_context, self->buffers[i].name);
    self->buffers[i].name = 0;
  }

  // mpv's (in its isolated context). Whatever this thread had current (GDK's
  // GL context on the platform thread) is put aside, then comes back.
  // Without the isolated context, they went with it (eglDestroyContext).
  if (video_output != NULL) {
    EGLDisplay display = video_output_get_egl_display(video_output);
    EGLContext context = video_output_get_egl_context(video_output);
    IsolatedEglSaved saved;
    EGLint error = EGL_SUCCESS;
    gboolean entered = FALSE;
    if (context != EGL_NO_CONTEXT) {
      entered = isolated_egl_enter(display, context, &saved, &error);
    }
    for (int i = 0; i < TEXTURE_GL_BUFFERS; i++) {
      TextureGLBuffer* b = &self->buffers[i];
      if (!entered) {
        b->texture = b->fbo = 0;
      }
      texture_gl_free_buffer(display, b);
    }
    if (context != EGL_NO_CONTEXT) {
      isolated_egl_leave(display, &saved);
    }
  }
  self->video_output = NULL;
  G_OBJECT_CLASS(texture_gl_parent_class)->dispose(object);
}

static void texture_gl_finalize(GObject* object) {
  TextureGL* self = TEXTURE_GL(object);
  g_mutex_clear(&self->mutex);
  g_cond_clear(&self->cond);
  G_OBJECT_CLASS(texture_gl_parent_class)->finalize(object);
}

static void texture_gl_class_init(TextureGLClass* klass) {
  FL_TEXTURE_GL_CLASS(klass)->populate = texture_gl_populate_texture;
  G_OBJECT_CLASS(klass)->dispose = texture_gl_dispose;
  G_OBJECT_CLASS(klass)->finalize = texture_gl_finalize;
}

TextureGL* texture_gl_new(VideoOutput* video_output) {
  init_egl_image_extensions();
  TextureGL* self = TEXTURE_GL(g_object_new(texture_gl_get_type(), NULL));
  self->video_output = video_output;
  return self;
}

gboolean texture_gl_populate_texture(FlTextureGL* texture,
                                     guint32* target,
                                     guint32* name,
                                     guint32* width,
                                     guint32* height,
                                     GError** error) {
  TextureGL* self = TEXTURE_GL(texture);
  // Names of disposed textures made in this context
  texture_gl_delete_pending_names();
  self->name_context = eglGetCurrentContext();

  g_mutex_lock(&self->mutex);
  if (self->fresh) {
    int shown = self->front;
    self->front = self->ready;
    self->ready = shown;
    self->fresh = FALSE;
  }
  // From here on this thread's own, until the next call
  TextureGLBuffer* b = &self->buffers[self->front];
  g_mutex_unlock(&self->mutex);

  *target = GL_TEXTURE_2D;
  if (b->image == EGL_NO_IMAGE_KHR) {
    // No picture yet
    if (self->empty_name == 0) {
      glGenTextures(1, &self->empty_name);
      glBindTexture(GL_TEXTURE_2D, self->empty_name);
      glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 1, 1, 0, GL_RGBA,
                   GL_UNSIGNED_BYTE, NULL);
      glBindTexture(GL_TEXTURE_2D, 0);
    }
    *name = self->empty_name;
    *width = 1;
    *height = 1;
    return TRUE;
  }

  if (b->name == 0 || b->name_serial != b->serial) {
    if (b->name != 0) {
      glDeleteTextures(1, &b->name);
    }
    glGenTextures(1, &b->name);
    glBindTexture(GL_TEXTURE_2D, b->name);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glEGLImageTargetTexture2DOES(GL_TEXTURE_2D, b->image);
    glBindTexture(GL_TEXTURE_2D, 0);
    b->name_serial = b->serial;
  }
  *name = b->name;
  *width = b->width;
  *height = b->height;
  if (self->shown_width != b->width || self->shown_height != b->height) {
    self->shown_width = b->width;
    self->shown_height = b->height;
    // Notify Flutter about dimension change
    video_output_notify_texture_update(self->video_output);
  }
  return TRUE;
}
