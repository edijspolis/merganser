#include "drops.h"

// Implements GtkWidget::drag-motion. It comes with every move, so only the
// first one is told.
static gboolean over_cb(GtkWidget* view, GdkDragContext* context, gint x,
                        gint y, guint time, gpointer data) {
  if (g_object_get_data(G_OBJECT(view), "held") != nullptr) return FALSE;
  if (gtk_drag_dest_find_target(view, context, nullptr) == GDK_NONE)
    return FALSE;
  g_object_set_data(G_OBJECT(view), "held", GINT_TO_POINTER(1));
  g_autoptr(FlValue) on = fl_value_new_bool(TRUE);
  fl_method_channel_invoke_method(FL_METHOD_CHANNEL(data), "over", on, nullptr,
                                  nullptr, nullptr);
  // GTK answers the other program.
  return FALSE;
}

// Implements GtkWidget::drag-leave, which also comes right before a drop.
static void leave_cb(GtkWidget* view, GdkDragContext* context, guint time,
                     gpointer data) {
  if (g_object_steal_data(G_OBJECT(view), "held") == nullptr) return;
  g_autoptr(FlValue) on = fl_value_new_bool(FALSE);
  fl_method_channel_invoke_method(FL_METHOD_CHANNEL(data), "over", on, nullptr,
                                  nullptr, nullptr);
}

// Implements GtkWidget::drag-data-received.
static void drop_cb(GtkWidget* view, GdkDragContext* context, gint x, gint y,
                    GtkSelectionData* dropped, guint info, guint time,
                    gpointer data) {
  g_auto(GStrv) uris = gtk_selection_data_get_uris(dropped);
  g_autoptr(FlValue) paths = fl_value_new_list();
  for (gchar** uri = uris; uri != nullptr && *uri != nullptr; uri++) {
    g_autoptr(GFile) file = g_file_new_for_uri(*uri);
    // Also finds where a folder of a server is mounted.
    g_autofree gchar* path = g_file_get_path(file);
    if (path != nullptr && g_utf8_validate(path, -1, nullptr))
      fl_value_append_take(paths, fl_value_new_string(path));
  }
  fl_method_channel_invoke_method(FL_METHOD_CHANNEL(data), "drop", paths,
                                  nullptr, nullptr, nullptr);
}

void take_drops(FlView* view) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  FlMethodChannel* channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "merganser/drops", FL_METHOD_CODEC(codec));
  g_object_set_data_full(G_OBJECT(view), "drops", channel, g_object_unref);

  // Always a copy: with a move, the other program would delete the folder.
  gtk_drag_dest_set(GTK_WIDGET(view), GTK_DEST_DEFAULT_ALL, nullptr, 0,
                    GDK_ACTION_COPY);
  gtk_drag_dest_add_uri_targets(GTK_WIDGET(view));
  g_signal_connect(view, "drag-motion", G_CALLBACK(over_cb), channel);
  g_signal_connect(view, "drag-leave", G_CALLBACK(leave_cb), channel);
  g_signal_connect(view, "drag-data-received", G_CALLBACK(drop_cb), channel);
}
