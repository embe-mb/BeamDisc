// This file is a part of media_kit
// (https://github.com/media-kit/media-kit).
//
// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
// All rights reserved.
// Use of this source code is governed by MIT license that can be found in the
// LICENSE file.

#ifndef TEXTURE_GL_H_
#define TEXTURE_GL_H_

#include <flutter_linux/flutter_linux.h>

#include "video_output.h"

#define TEXTURE_GL_TYPE (texture_gl_get_type())

G_DECLARE_FINAL_TYPE(TextureGL, texture_gl, TEXTURE_GL, TEXTURE_GL, FlTextureGL)

#define TEXTURE_GL(obj) \
  (G_TYPE_CHECK_INSTANCE_CAST((obj), texture_gl_get_type(), TextureGL))

TextureGL* texture_gl_new(VideoOutput* video_output);

/**
 * @brief BeamDisc: starts the thread mpv draws on, once |video_output| has its
 * render context, and stops it, before that context is freed.
 */
void texture_gl_start(TextureGL* self);
void texture_gl_stop(TextureGL* self);

/**
 * @brief BeamDisc: draws mpv's current picture and shows it when due. Any
 * thread.
 */
void texture_gl_draw(TextureGL* self);

/**
 * @brief BeamDisc: glDrawArrays for mpv, in strips with a pause for others
 * between them.
 */
void texture_gl_draw_arrays(guint32 mode, gint32 first, gint32 count);

/**
 * @brief Populates texture with video frame.
 */
gboolean texture_gl_populate_texture(FlTextureGL* texture,
                                     guint32* target,
                                     guint32* name,
                                     guint32* width,
                                     guint32* height,
                                     GError** error);

#endif  // TEXTURE_GL_H_
