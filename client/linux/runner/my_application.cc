#include "my_application.h"

#include <flutter_linux/flutter_linux.h>

#include <cstring>

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* window;
  FlMethodChannel* window_channel;
  gboolean fullscreen;
  // The window's size before it was fitted to a disc's video.
  gboolean size_saved;
  gint saved_w, saved_h;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Size the window so the picture shows at the video's own size, plus the
// app's controls around it ([extra_w, extra_h], in device pixels), never
// larger than 90% of the monitor. Left alone (FALSE) while fullscreen or
// maximised.
static gboolean fit_video(MyApplication* self, gint video_w, gint video_h, gint extra_w, gint extra_h) {
  GtkWindow* w = self->window;
  if (self->fullscreen || gtk_window_is_maximized(w) || video_w <= 0 || video_h <= 0) return FALSE;
  if (!self->size_saved) {
    gtk_window_get_size(w, &self->saved_w, &self->saved_h);
    self->size_saved = TRUE;
  }
  const gint scale = MAX(1, gtk_widget_get_scale_factor(GTK_WIDGET(w)));
  GdkRectangle area = {0, 0, 1920, 1080};
  GdkWindow* gw = gtk_widget_get_window(GTK_WIDGET(w));
  if (gw != nullptr) {
    GdkMonitor* m = gdk_display_get_monitor_at_window(gdk_window_get_display(gw), gw);
    if (m != nullptr) gdk_monitor_get_workarea(m, &area);
  }
  const double ex_w = (double)extra_w / scale, ex_h = (double)extra_h / scale;
  const double room_w = area.width * 0.9 - ex_w, room_h = area.height * 0.9 - ex_h;
  if (room_w <= 0 || room_h <= 0) return TRUE;
  const double shrink = MIN(1.0, MIN(room_w / video_w, room_h / video_h));
  gtk_window_resize(w, (gint)(video_w * shrink + ex_w + 0.5), (gint)(video_h * shrink + ex_h + 0.5));
  return TRUE;
}

static void restore_size(MyApplication* self) {
  if (!self->size_saved) return;
  self->size_saved = FALSE;
  if (!self->fullscreen && !gtk_window_is_maximized(self->window)) {
    gtk_window_resize(self->window, self->saved_w, self->saved_h);
  }
}

// "beamdisc/window": setFullScreen(bool), fitVideo([w, h, extraW, extraH])
// and restoreSize; nothing else is accepted.
static void window_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                           gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_autoptr(FlMethodResponse) response = nullptr;
  FlValue* args = fl_method_call_get_args(call);
  const gchar* name = fl_method_call_get_name(call);
  if (strcmp(name, "setFullScreen") == 0) {
    if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_BOOL) {
      response = FL_METHOD_RESPONSE(
          fl_method_error_response_new("bad_args", "expected a bool", nullptr));
    } else {
      self->fullscreen = fl_value_get_bool(args);
      if (self->fullscreen) {
        gtk_window_fullscreen(self->window);
      } else {
        gtk_window_unfullscreen(self->window);
      }
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
    }
  } else if (strcmp(name, "fitVideo") == 0) {
    gboolean ok = args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_LIST &&
                  fl_value_get_length(args) == 4;
    gint64 v[4] = {0, 0, 0, 0};
    for (int i = 0; ok && i < 4; i++) {
      FlValue* n = fl_value_get_list_value(args, i);
      ok = fl_value_get_type(n) == FL_VALUE_TYPE_INT;
      if (ok) v[i] = fl_value_get_int(n);
      ok = ok && v[i] >= 0 && v[i] <= 20000;
    }
    if (!ok) {
      response = FL_METHOD_RESPONSE(fl_method_error_response_new(
          "bad_args", "expected [w, h, extraW, extraH]", nullptr));
    } else {
      g_autoptr(FlValue) done =
          fl_value_new_bool(fit_video(self, (gint)v[0], (gint)v[1], (gint)v[2], (gint)v[3]));
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(done));
    }
  } else if (strcmp(name, "restoreSize") == 0) {
    restore_size(self);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  gtk_window_set_default_size(window, 1280, 720);

  // If you want to use a header bar, uncomment the following lines.
  // Header bars are commonly used in GNOME based desktop environments and
  // allow additional widgets to be added to the title bar.
  // See https://docs.gtk.org/gtk3/class.HeaderBar.html
  // GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  // gtk_widget_show(GTK_WIDGET(header_bar));
  // gtk_header_bar_set_show_close_button(header_bar, TRUE);
  // gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));

  gtk_window_set_title(window, "BeamDisc");

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  self->window = window;
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "beamdisc/window", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->window_channel,
                                            window_call_cb, self, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->window_channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
