#include "my_application.h"

#include <flutter_linux/flutter_linux.h>

#include <cstring>

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* window;
  FlMethodChannel* channel;
  GtkStatusIcon* tray_icon;
  gchar* icon_path;
  gboolean close_to_tray;
  gboolean quitting;
  gint unread_count;
  gint last_chat_id;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static void show_main_window(MyApplication* self);
static void invoke_notification_clicked(MyApplication* self, gint chat_id);
static void update_tray_tooltip(MyApplication* self);

static gboolean tray_is_embedded(MyApplication* self) {
  if (self->tray_icon == nullptr) return FALSE;
  G_GNUC_BEGIN_IGNORE_DEPRECATIONS
  return gtk_status_icon_is_embedded(self->tray_icon);
  G_GNUC_END_IGNORE_DEPRECATIONS
}

static void tray_menu_show_cb(GtkMenuItem* item, gpointer user_data) {
  (void)item;
  show_main_window(MY_APPLICATION(user_data));
}

static void tray_menu_quit_cb(GtkMenuItem* item, gpointer user_data) {
  (void)item;
  MyApplication* self = MY_APPLICATION(user_data);
  self->quitting = TRUE;
  g_application_quit(G_APPLICATION(self));
}

static void tray_popup_menu_cb(GtkStatusIcon* icon,
                               guint button,
                               guint activate_time,
                               gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  GtkWidget* menu = gtk_menu_new();
  GtkWidget* show_item = gtk_menu_item_new_with_label("显示 Nagigram");
  GtkWidget* quit_item = gtk_menu_item_new_with_label("退出");
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), show_item);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), gtk_separator_menu_item_new());
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), quit_item);
  g_signal_connect(show_item, "activate", G_CALLBACK(tray_menu_show_cb), self);
  g_signal_connect(quit_item, "activate", G_CALLBACK(tray_menu_quit_cb), self);
  g_signal_connect(menu, "deactivate", G_CALLBACK(gtk_widget_destroy),
                   nullptr);
  if (self->window != nullptr) {
    gtk_menu_attach_to_widget(GTK_MENU(menu), GTK_WIDGET(self->window),
                              nullptr);
  }
  gtk_widget_show_all(menu);
  G_GNUC_BEGIN_IGNORE_DEPRECATIONS
  gtk_menu_popup(GTK_MENU(menu), nullptr, nullptr,
                 gtk_status_icon_position_menu, icon, button, activate_time);
  G_GNUC_END_IGNORE_DEPRECATIONS
}

static void tray_activate_cb(GtkStatusIcon* icon, gpointer user_data) {
  (void)icon;
  show_main_window(MY_APPLICATION(user_data));
}

static void create_tray_icon(MyApplication* self) {
  if (self->tray_icon != nullptr || self->icon_path == nullptr) return;
  G_GNUC_BEGIN_IGNORE_DEPRECATIONS
  self->tray_icon = gtk_status_icon_new_from_file(self->icon_path);
  if (self->tray_icon == nullptr) return;
  gtk_status_icon_set_tooltip_text(self->tray_icon, "Nagigram");
  gtk_status_icon_set_visible(self->tray_icon, TRUE);
  G_GNUC_END_IGNORE_DEPRECATIONS
  g_signal_connect(self->tray_icon, "activate", G_CALLBACK(tray_activate_cb),
                   self);
  g_signal_connect(self->tray_icon, "popup-menu",
                   G_CALLBACK(tray_popup_menu_cb), self);
}

static void update_tray_tooltip(MyApplication* self) {
  if (self->tray_icon == nullptr) return;
  g_autofree gchar* tip =
      self->unread_count > 0
          ? g_strdup_printf("Nagigram · %d 条未读", self->unread_count)
          : g_strdup("Nagigram");
  G_GNUC_BEGIN_IGNORE_DEPRECATIONS
  gtk_status_icon_set_tooltip_text(self->tray_icon, tip);
  G_GNUC_END_IGNORE_DEPRECATIONS
}

static void show_main_window(MyApplication* self) {
  if (self->window == nullptr) return;
  gtk_widget_show(GTK_WIDGET(self->window));
  gtk_window_deiconify(self->window);
  gtk_window_present(self->window);
}

static void invoke_notification_clicked(MyApplication* self, gint chat_id) {
  if (self->channel == nullptr) return;
  g_autoptr(FlValue) args = fl_value_new_map();
  fl_value_set_string_take(args, "chatId",
                           fl_value_new_int(static_cast<int64_t>(chat_id)));
  fl_method_channel_invoke_method(self->channel, "notificationClicked", args,
                                  nullptr, nullptr, nullptr);
}

static void show_action_cb(GSimpleAction* action,
                           GVariant* parameter,
                           gpointer user_data) {
  (void)action;
  (void)parameter;
  show_main_window(MY_APPLICATION(user_data));
}

static void chat_action_cb(GSimpleAction* action,
                           GVariant* parameter,
                           gpointer user_data) {
  (void)action;
  MyApplication* self = MY_APPLICATION(user_data);
  gint chat_id = 0;
  if (parameter != nullptr &&
      g_variant_is_of_type(parameter, G_VARIANT_TYPE_INT32)) {
    chat_id = g_variant_get_int32(parameter);
  }
  show_main_window(self);
  invoke_notification_clicked(self, chat_id);
}

static const GActionEntry app_actions[] = {
    {"show", show_action_cb, nullptr, nullptr, nullptr, {0, 0, 0}},
    {"chat", chat_action_cb, "i", nullptr, nullptr, {0, 0, 0}},
};

static void send_desktop_notification(MyApplication* self,
                                      const gchar* title,
                                      const gchar* body,
                                      gint chat_id,
                                      const gchar* avatar_path) {
  self->last_chat_id = chat_id;
  GNotification* notification = g_notification_new(title);
  g_notification_set_body(notification, body);
  if (avatar_path != nullptr && avatar_path[0] != '\0' &&
      g_file_test(avatar_path, G_FILE_TEST_IS_REGULAR)) {
    GFile* avatar_file = g_file_new_for_path(avatar_path);
    GIcon* avatar_icon = g_file_icon_new(avatar_file);
    g_notification_set_icon(notification, avatar_icon);
    g_object_unref(avatar_icon);
    g_object_unref(avatar_file);
  }
  g_notification_set_default_action_and_target_value(
      notification, "app.chat", g_variant_new_int32(chat_id));
  g_application_send_notification(G_APPLICATION(self), "nagigram-message",
                                  notification);
  g_object_unref(notification);
}

static gboolean window_delete_cb(GtkWidget* widget,
                                 GdkEvent* event,
                                 gpointer user_data) {
  (void)event;
  MyApplication* self = MY_APPLICATION(user_data);
  if (self->close_to_tray && !self->quitting && tray_is_embedded(self)) {
    gtk_widget_hide(widget);
    return TRUE;
  }
  return FALSE;
}

static void window_destroy_cb(GtkWidget* widget, gpointer user_data) {
  (void)widget;
  MyApplication* self = MY_APPLICATION(user_data);
  self->window = nullptr;
}

static void desktop_method_cb(FlMethodChannel* channel,
                              FlMethodCall* method_call,
                              gpointer user_data) {
  (void)channel;
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  FlValue* args = fl_method_call_get_args(method_call);

  if (g_strcmp0(method, "configure") == 0) {
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* close = fl_value_lookup_string(args, "closeToTray");
      if (close != nullptr && fl_value_get_type(close) == FL_VALUE_TYPE_BOOL) {
        self->close_to_tray = fl_value_get_bool(close);
      }
    }
    fl_method_call_respond_success(method_call, fl_value_new_bool(TRUE),
                                   nullptr);
    return;
  }
  if (g_strcmp0(method, "setUnreadCount") == 0) {
    gint64 count = 0;
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_INT) {
      count = fl_value_get_int(args);
    }
    self->unread_count = count > 0 ? static_cast<gint>(count) : 0;
    update_tray_tooltip(self);
    fl_method_call_respond_success(method_call, fl_value_new_bool(TRUE),
                                   nullptr);
    return;
  }
  if (g_strcmp0(method, "showNotification") == 0) {
    const gchar* title = "Nagigram";
    const gchar* body = "收到一条新消息";
    const gchar* avatar_path = nullptr;
    gint chat_id = 0;
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* title_value = fl_value_lookup_string(args, "title");
      if (title_value != nullptr &&
          fl_value_get_type(title_value) == FL_VALUE_TYPE_STRING) {
        title = fl_value_get_string(title_value);
      }
      FlValue* body_value = fl_value_lookup_string(args, "body");
      if (body_value != nullptr &&
          fl_value_get_type(body_value) == FL_VALUE_TYPE_STRING) {
        body = fl_value_get_string(body_value);
      }
      FlValue* avatar_value = fl_value_lookup_string(args, "avatarPath");
      if (avatar_value != nullptr &&
          fl_value_get_type(avatar_value) == FL_VALUE_TYPE_STRING) {
        avatar_path = fl_value_get_string(avatar_value);
      }
      FlValue* chat_value = fl_value_lookup_string(args, "chatId");
      if (chat_value != nullptr &&
          fl_value_get_type(chat_value) == FL_VALUE_TYPE_INT) {
        chat_id = static_cast<gint>(fl_value_get_int(chat_value));
      }
    }
    if (self->window != nullptr && gtk_window_is_active(self->window)) {
      fl_method_call_respond_success(method_call, fl_value_new_bool(TRUE),
                                     nullptr);
      return;
    }
    send_desktop_notification(self, title, body, chat_id, avatar_path);
    fl_method_call_respond_success(method_call, fl_value_new_bool(TRUE),
                                   nullptr);
    return;
  }
  if (g_strcmp0(method, "showWindow") == 0) {
    show_main_window(self);
    fl_method_call_respond_success(method_call, fl_value_new_bool(TRUE),
                                   nullptr);
    return;
  }
  if (g_strcmp0(method, "quit") == 0) {
    self->quitting = TRUE;
    fl_method_call_respond_success(method_call, fl_value_new_bool(TRUE),
                                   nullptr);
    g_application_quit(G_APPLICATION(self));
    return;
  }
  fl_method_call_respond_not_implemented(method_call, nullptr);
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  GtkWidget* toplevel = gtk_widget_get_toplevel(GTK_WIDGET(view));
  if (toplevel != nullptr) {
    gtk_widget_show(toplevel);
  }
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->window = window;
  gtk_window_set_default_size(window, 1200, 760);

  // If you want to use a header bar, uncomment the following lines.
  // Header bars are commonly used in GNOME based desktop environments and
  // allow additional widgets to be added to the title bar.
  // See https://docs.gtk.org/gtk3/class.HeaderBar.html
  // GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  // gtk_widget_show(GTK_WIDGET(header_bar));
  // gtk_header_bar_set_show_close_button(header_bar, TRUE);
  // gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));

  gtk_window_set_title(window, "Nagigram");
  {
    // 窗口 / 任务栏图标：与 Windows、Android 同一张品牌图标
    // （bundle/data/flutter_assets/assets/app_icon.png）。
    g_autofree gchar* exe = g_file_read_link("/proc/self/exe", nullptr);
    if (exe != nullptr) {
      g_autofree gchar* dir = g_path_get_dirname(exe);
      self->icon_path = g_build_filename(
          dir, "data", "flutter_assets", "assets", "app_icon.png", nullptr);
      gtk_window_set_icon_from_file(window, self->icon_path, nullptr);
    }
  }

  g_signal_connect(window, "delete-event", G_CALLBACK(window_delete_cb), self);
  g_signal_connect(window, "destroy", G_CALLBACK(window_destroy_cb), self);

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

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  FlBinaryMessenger* messenger =
      fl_engine_get_binary_messenger(fl_view_get_engine(view));
  self->channel = fl_method_channel_new(
      messenger, "nagigram/desktop_host", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, desktop_method_cb,
                                            self, nullptr);
  create_tray_icon(self);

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
  MyApplication* self = MY_APPLICATION(application);
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
  g_action_map_add_action_entries(G_ACTION_MAP(application), app_actions,
                                  G_N_ELEMENTS(app_actions), self);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  if (self->channel != nullptr) {
    fl_method_channel_set_method_call_handler(self->channel, nullptr, nullptr,
                                              nullptr);
    g_object_unref(self->channel);
    self->channel = nullptr;
  }
  if (self->tray_icon != nullptr) {
    g_signal_handlers_disconnect_by_data(self->tray_icon, self);
    g_object_unref(self->tray_icon);
    self->tray_icon = nullptr;
  }
  g_clear_pointer(&self->icon_path, g_free);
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
