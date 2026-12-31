#include "my_application.h"

#include <flutter_linux/flutter_linux.h>

#include "drops.h"
#include "flutter/generated_plugin_registrant.h"
#include "frames.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Shows the duck in the taskbar and the window switcher.
static void set_icon() {
  g_autofree gchar* self = g_file_read_link("/proc/self/exe", nullptr);
  if (self == nullptr) return;
  g_autofree gchar* folder = g_path_get_dirname(self);
  g_autofree gchar* icon =
      g_build_filename(folder, "data", "flutter_assets", "assets", "icon",
                       "merganser.png", nullptr);
  gtk_window_set_default_icon_from_file(icon, nullptr);
}

static GtkWidget* shown_view = nullptr;

// Implements AtkComponent::get_extents for everything inside the view.
static void view_extents(AtkComponent* component, gint* x, gint* y,
                         gint* width, gint* height, AtkCoordType type) {
  *x = *y = *width = *height = 0;
  if (shown_view == nullptr) return;
  atk_component_get_extents(ATK_COMPONENT(gtk_widget_get_accessible(shown_view)),
                            x, y, width, height, type);
}

// Implements AtkComponent::get_position for everything inside the view.
static void view_position(AtkComponent* component, gint* x, gint* y,
                          AtkCoordType type) {
  gint width, height;
  view_extents(component, x, y, &width, &height, type);
}

// Implements AtkComponent::get_size for everything inside the view.
static void view_size(AtkComponent* component, gint* width, gint* height) {
  gint x, y;
  view_extents(component, &x, &y, width, height, ATK_XY_WINDOW);
}

static gint (*count_children)(AtkObject*) = nullptr;

static void answer_here(gpointer accessible_class) {
  auto* component = static_cast<AtkComponentIface*>(
      g_type_interface_peek(accessible_class, ATK_TYPE_COMPONENT));
  if (component == nullptr) return;
  component->get_extents = view_extents;
  component->get_position = view_position;
  component->get_size = view_size;
}

// Implements AtkObject::get_n_children for the view.
static gint view_n_children(AtkObject* accessible) {
  answer_here(ATK_OBJECT_GET_CLASS(accessible));
  return count_children(accessible);
}

// Lets screen readers, on-screen keyboards and the like ask where things are
// without freezing the window.
//
// Flutter puts its accessibility tree behind an AtkPlug, which is meant for
// content of another process. To find out where a plug is, the ATK bridge
// (seen in 2.38) sends a D-Bus message to the process around it and waits. Here
// that is this same thread, so nobody answers and the window hangs for 25
// seconds, each time a text field gets the focus. The widget knows the answer.
//
// The bridge puts its functions in place when it hears that the plug is
// embedded, some time after the start, and counts the children right after
// that. So this is when they are replaced.
static void keep_accessibility_from_hanging(GtkWidget* view) {
  GType type = g_type_from_name("FlViewAccessible");
  if (count_children != nullptr || !g_type_is_a(type, ATK_TYPE_OBJECT)) return;
  g_set_weak_pointer(&shown_view, view);
  // Never released, so that the change stays.
  gpointer accessible_class = g_type_class_ref(type);
  count_children = ATK_OBJECT_CLASS(accessible_class)->get_n_children;
  ATK_OBJECT_CLASS(accessible_class)->get_n_children = view_n_children;
  answer_here(accessible_class);
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  set_icon();
  frames_are_opaque();
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  gtk_window_set_default_size(window, 1440, 900);

  // If you want to use a header bar, uncomment the following lines.
  // Header bars are commonly used in GNOME based desktop environments and
  // allow additional widgets to be added to the title bar.
  // See https://docs.gtk.org/gtk3/class.HeaderBar.html
  // GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  // gtk_widget_show(GTK_WIDGET(header_bar));
  // gtk_header_bar_set_show_close_button(header_bar, TRUE);
  // gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));

  gtk_window_set_title(window, "Merganser");

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // The colour of deep water, so that resizing doesn't flash.
  gdk_rgba_parse(&background_color, "#062621");
  fl_view_set_background_color(view, &background_color);
  // Below this size the screens stop fitting.
  gtk_widget_set_size_request(GTK_WIDGET(view), 900, 600);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));
  keep_accessibility_from_hanging(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));
  take_drops(view);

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
