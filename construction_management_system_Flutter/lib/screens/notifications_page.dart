import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_theme.dart';
import '../theme/responsive.dart';
import '../services/api_service.dart';
import '../services/app_settings.dart';
import '../l10n/app_strings.dart';
import '../models/notification.dart';
import '../widgets/guided_empty_state.dart';
import '../widgets/loading_skeleton.dart';
import '../widgets/failure_state.dart';
import '../widgets/app_scrollbar.dart';
import '../widgets/notification_list_tile.dart';
import 'projects_page.dart';
import 'tasks_page.dart';
import 'workers_page.dart';
import 'attendance_page.dart';
import 'files_page.dart';

/// Notification centre.
///
/// Daily Reports and Issues were removed from the backend, so this page only
/// renders the notification feed plus the notification preference dialog.
class NotificationsPage extends StatefulWidget {
  const NotificationsPage({super.key});

  @override
  State<NotificationsPage> createState() => _NotificationsPageState();
}

class _NotificationsPageState extends State<NotificationsPage>
    with WidgetsBindingObserver {
  bool _loading = true;
  Object? _loadError;
  int _unreadCount = 0;
  List<NotificationItem> _items = [];
  NotificationSettings? _settings;
  Timer? _pollTimer;

  /// Always-visible scrollbar for the notification feed.
  final ScrollController _notifScrollCtrl = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AppColors.darkMode.addListener(_rebuild);
    AppSettings.lang.addListener(_rebuild);
    _load();
    _startPoll();
  }

  void _startPoll() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 30), (_) => _refreshCount());
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _notifScrollCtrl.dispose();
    WidgetsBinding.instance.removeObserver(this);
    AppColors.darkMode.removeListener(_rebuild);
    AppSettings.lang.removeListener(_rebuild);
    _pollTimer?.cancel();
    super.dispose();
  }

  /// Pause polling when app is backgrounded, resume when foregrounded.
  /// This prevents unnecessary network requests (and battery drain) when
  /// the user is not actively using the app.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _startPoll();
      _refreshCount(); // immediate refresh after returning to foreground
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _pollTimer?.cancel();
      _pollTimer = null;
    }
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final results = await Future.wait([
        ApiService().getNotifications(),
        ApiService().getUnreadCount(),
      ]);
      _items = (results[0] as List)
          .map((e) => NotificationItem.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      _unreadCount = results[1] as int;
      _loadError = null;
    } catch (e) {
      _loadError = e;
      toast('Failed to load notifications: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _refreshCount() async {
    try {
      final c = await ApiService().getUnreadCount();
      if (mounted) setState(() => _unreadCount = c);
    } catch (_) {}
  }

  Future<void> _markRead(NotificationItem item) async {
    if (item.isRead) return;
    try {
      await ApiService().markNotificationRead(item.notificationId);
      if (mounted) {
        setState(() {
          _items = _items.map((e) {
            if (e.notificationId == item.notificationId) {
              return NotificationItem(
                notificationId: e.notificationId,
                supervisorId: e.supervisorId,
                notificationType: e.notificationType,
                title: e.title,
                content: e.content,
                relatedEntityType: e.relatedEntityType,
                relatedEntityId: e.relatedEntityId,
                isRead: true,
                createdAt: e.createdAt,
                readAt: DateTime.now(),
              );
            }
            return e;
          }).toList();
          _unreadCount = (_unreadCount - 1).clamp(0, 9999);
        });
      }
    } catch (e) {
      toast('Failed: $e');
    }
  }

  Future<void> _markAllRead() async {
    try {
      await ApiService().markAllNotificationsRead();
      if (mounted) {
        setState(() {
          _items = _items.map((e) => NotificationItem(
                notificationId: e.notificationId,
                supervisorId: e.supervisorId,
                notificationType: e.notificationType,
                title: e.title,
                content: e.content,
                relatedEntityType: e.relatedEntityType,
                relatedEntityId: e.relatedEntityId,
                isRead: true,
                createdAt: e.createdAt,
                readAt: DateTime.now(),
              )).toList();
          _unreadCount = 0;
        });
      }
    } catch (e) {
      toast('Failed: $e');
    }
  }

  Future<void> _openSettings() async {
    NotificationSettings settings;
    String? loadError;
    try {
      final raw = await ApiService().getNotificationSettings();
      settings = NotificationSettings.fromJson(Map<String, dynamic>.from(raw));
    } catch (e) {
      // Fall back to the last known / default values but tell the user the
      // dialog is not showing what the server currently has.
      settings = _settings ?? NotificationSettings();
      loadError = '$e';
    }
    _settings = settings;
    if (!mounted) return;

    await showDialog(
      context: context,
      builder: (ctx) {
        var saving = false;
        return StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: Text(AppStrings.t('notif.settingsTitle'),
                style: GoogleFonts.inter(fontWeight: FontWeight.w700, fontSize: 17)),
            shape: RoundedRectangleBorder(borderRadius: AppRadius.rMd),
            content: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (loadError != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      AppStrings.t('notif.settingsLoadFallback'),
                      style: GoogleFonts.inter(fontSize: 12, color: AppColors.textMuted),
                    ),
                  ),
                _switch(AppStrings.t('notif.settingsAttendance'), settings.notifAttendance,
                    (v) => setDialogState(() => settings.notifAttendance = v)),
                _switch(AppStrings.t('notif.settingsTaskOverdue'), settings.notifTaskOverdue,
                    (v) => setDialogState(() => settings.notifTaskOverdue = v)),
                _switch(AppStrings.t('notif.settingsTaskAssigned'), settings.notifTaskAssigned,
                    (v) => setDialogState(() => settings.notifTaskAssigned = v)),
                const Divider(height: 20),
                _switch(AppStrings.t('notif.settingsEmail'), settings.notifEmail,
                    (v) => setDialogState(() => settings.notifEmail = v)),
                _switch(AppStrings.t('notif.settingsPush'), settings.notifPush,
                    (v) => setDialogState(() => settings.notifPush = v)),
              ]),
            ),
            actions: [
              TextButton(
                  onPressed: saving ? null : () => Navigator.pop(ctx),
                  child: Text(AppStrings.t('common.cancel'))),
              ElevatedButton(
                onPressed: saving
                    ? null
                    : () async {
                        setDialogState(() => saving = true);
                        try {
                          await ApiService().updateNotificationSettings(settings.toJson());
                          _settings = settings;
                          if (ctx.mounted) Navigator.pop(ctx);
                          toast(AppStrings.t('notif.settingsSaved'));
                        } catch (e) {
                          if (ctx.mounted) setDialogState(() => saving = false);
                          toast('${AppStrings.t('notif.settingsSaveFailed')}: ${_settingsError(e)}');
                        }
                      },
                child: saving
                    ? const SizedBox(
                        width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(AppStrings.t('common.save')),
              ),
            ],
          ),
        );
      },
    );
  }

  /// Keep server errors readable in a toast instead of dumping a Dio stack.
  String _settingsError(Object e) {
    final s = e.toString();
    if (s.contains('SocketException') || s.contains('Connection')) {
      return 'cannot reach the server';
    }
    if (s.contains('timeout')) return 'request timed out';
    return s.length > 120 ? '${s.substring(0, 120)}…' : s;
  }

  Widget _switch(String label, bool value, ValueChanged<bool> onChanged) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(label,
          style: GoogleFonts.inter(fontSize: 13.5, fontWeight: FontWeight.w600, color: AppColors.textPrimary)),
      value: value,
      activeThumbColor: AppColors.accent,
      onChanged: onChanged,
    );
  }

  void _navigateToRelated(NotificationItem item) {
    final type = item.relatedEntityType?.toLowerCase() ?? '';
    Widget Function()? builder;
    if (type == 'project') builder = () => const ProjectsPage();
    if (type == 'task') builder = () => const TasksPage();
    if (type == 'worker') builder = () => const WorkersPage();
    if (type == 'attendance') builder = () => const AttendancePage();
    if (type == 'file' && item.relatedEntityId != null) {
      builder = () => FilesPage(initialFileId: item.relatedEntityId);
    }
    if (builder != null) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => builder!()));
    }
  }

  /// Unread counter chip shown next to the page title.
  Widget _unreadBadge() => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: AppColors.red,
          borderRadius: AppRadius.rMd,
        ),
        child: Text('$_unreadCount',
            style: GoogleFonts.inter(
                color: AppColors.onAccent, fontSize: 13, fontWeight: FontWeight.w800)),
      );

  Widget _titleRow() => Row(mainAxisSize: MainAxisSize.min, children: [
        Text(AppStrings.t('notif.title'),
            style: GoogleFonts.inter(fontWeight: FontWeight.w700, fontSize: 17)),
        if (_unreadCount > 0) ...[
          const SizedBox(width: 8),
          _unreadBadge(),
        ],
      ]);

  List<Widget> _headerActions() => [
        // Icon-only actions keep the header safe for long translated labels
        // (e.g. "Tandakan semua dibaca") on narrow phones.
        if (_items.any((e) => !e.isRead))
          IconButton(
            onPressed: _markAllRead,
            icon: const Icon(Icons.done_all_rounded, size: 20),
            color: AppColors.accent,
            tooltip: AppStrings.t('notif.markAllRead'),
          ),
        IconButton(
          icon: Icon(Icons.settings_outlined, color: AppColors.textSecondary),
          tooltip: AppStrings.t('notif.settingsTooltip'),
          onPressed: _openSettings,
        ),
      ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgMain,
      appBar: AppBar(
        backgroundColor: AppColors.bgCard,
        elevation: 0,
        scrolledUnderElevation: 0.5,
        surfaceTintColor: AppColors.transparent,
        shape: Border(bottom: BorderSide(color: AppColors.border)),
        centerTitle: false,
        title: _titleRow(),
        actions: _headerActions(),
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: AppBreakpoints.maxContentWidth),
          child: SizedBox(width: double.infinity, child: _buildFeed()),
        ),
      ),
    );
  }

  Widget _buildFeed() {
    if (_loading) return const SkeletonList(rows: 6);
    if (_items.isEmpty) {
      if (_loadError != null) return FailureState(error: _loadError, onRetry: _load);
      return _emptyState();
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: AppScrollbar(
        controller: _notifScrollCtrl,
        child: ListView.builder(
          controller: _notifScrollCtrl,
          padding: const EdgeInsets.symmetric(vertical: 8),
          itemCount: _items.length,
          addAutomaticKeepAlives: false,
          itemBuilder: (ctx, i) {
            final item = _items[i];
            return NotificationListTile(
              key: ValueKey('notif-${item.notificationId}'),
              item: item,
              onTap: () {
                _markRead(item);
                if (item.relatedEntityType != null &&
                    item.relatedEntityType!.isNotEmpty) {
                  _navigateToRelated(item);
                }
              },
            );
          },
        ),
      ),
    );
  }

  Widget _emptyState() => SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 20),
        child: GuidedEmptyState(
          icon: Icons.notifications_none_rounded,
          title: AppStrings.t('notif.noNotifications'),
          description: AppStrings.t('notif.allCaughtUp'),
          primaryLabel: AppStrings.t('common.retry'),
          primaryIcon: Icons.refresh_rounded,
          onPrimary: _load,
        ),
      );
}
