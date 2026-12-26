import '../services/app_settings.dart';

/// Centralised English / Bahasa Melayu string dictionary.
///
/// All UI copy that needs translation is declared here with an `en` and `ms`
/// variant. Use [AppStrings.t] to look up the current language string.
/// Uncovered copy stays as-is in the pages (fallback English).
class AppStrings {
  AppStrings._();

  static const Map<String, List<String>> _dict = {
    // ============ Common ============
    'common.save': ['Save', 'Simpan'],
    'common.cancel': ['Cancel', 'Batal'],
    'common.confirm': ['Confirm', 'Sahkan'],
    'common.delete': ['Delete', 'Padam'],
    'common.edit': ['Edit', 'Sunting'],
    'common.add': ['Add', 'Tambah'],
    'common.update': ['Update', 'Kemas kini'],
    'common.loading': ['Loading...', 'Memuatkan...'],
    'common.retry': ['Retry', 'Cuba semula'],

    // ============ Load failure states ============
    // Shown by FailureState / FailureInline (lib/widgets/failure_state.dart).
    'fail.offline.title': [
      'No internet connection',
      'Tiada sambungan internet'
    ],
    'fail.offline.desc': [
      'Check your Wi-Fi or mobile data, then tap retry.',
      'Semak Wi-Fi atau data mudah alih anda, kemudian ketik cuba semula.'
    ],
    'fail.timeout.title': [
      'The server took too long to respond',
      'Pelayan mengambil masa terlalu lama untuk membalas'
    ],
    'fail.timeout.desc': [
      'The site network may be slow. Try again in a moment.',
      'Rangkaian di tapak mungkin perlahan. Cuba lagi sebentar lagi.'
    ],
    'fail.server.title': ['Server error', 'Ralat pelayan'],
    'fail.server.desc': [
      'The server could not finish this request. Retry, or tell your manager if it keeps failing.',
      'Pelayan tidak dapat menyelesaikan permintaan ini. Cuba lagi, atau beritahu pengurus jika ia berterusan.'
    ],
    'fail.unknown.title': ['Could not load', 'Tidak dapat memuatkan'],
    'fail.unknown.desc': [
      'Something went wrong while loading this data. Try again.',
      'Sesuatu tidak kena semasa memuatkan data ini. Cuba lagi.'
    ],
    'common.success': ['Success', 'Berjaya'],
    'common.failed': ['Failed', 'Gagal'],
    'common.back': ['Back', 'Kembali'],
    'common.search': ['Search', 'Cari'],
    'common.all': ['All', 'Semua'],
    'common.none': ['None', 'Tiada'],
    'common.no_data': ['No data', 'Tiada data'],
    'common.error': ['Error', 'Ralat'],
    'common.actions': ['Actions', 'Tindakan'],
    'common.status': ['Status', 'Status'],
    'common.date': ['Date', 'Tarikh'],
    'common.time': ['Time', 'Masa'],
    'common.name': ['Name', 'Nama'],
    'common.project': ['Project', 'Projek'],
    'common.today': ['Today', 'Hari ini'],
    'common.view': ['View', 'Lihat'],
    'common.done': ['Done', 'Selesai'],
    'common.optional': ['(optional)', '(pilihan)'],
    'common.goodMorning': ['Good Morning', 'Selamat Pagi'],
    'common.goodAfternoon': ['Good Afternoon', 'Selamat Petang'],
    'common.goodEvening': ['Good Evening', 'Selamat Malam'],

    // ============ Language & Theme ============
    'settings.title': ['Language & Theme', 'Bahasa & Tema'],
    'settings.language': ['Language', 'Bahasa'],
    'settings.theme': ['Theme', 'Tema'],
    'settings.english': ['English', 'English'],
    'settings.bm': ['Bahasa Melayu', 'Bahasa Melayu'],
    'settings.light': ['Light', 'Cerah'],
    'settings.dark': ['Dark', 'Gelap'],
    'settings.system': ['Follow system', 'Ikut sistem'],
    'settings.lightTheme': ['Light theme', 'Tema cerah'],
    'settings.darkTheme': ['Dark theme', 'Tema gelap'],

    // ============ Login ============
    'login.title': ['Sign in to BuildSmart', 'Log masuk BuildSmart'],
    'login.welcome': ['Welcome back', 'Selamat kembali'],
    'login.username': ['Username', 'Nama pengguna'],
    'login.email': ['Email', 'E-mel'],
    'login.password': ['Password', 'Kata laluan'],
    'login.showPassword': ['Show password', 'Tunjuk kata laluan'],
    'login.hidePassword': ['Hide password', 'Sembunyi kata laluan'],
    'login.signIn': ['Sign in', 'Log masuk'],
    'login.signingIn': ['Signing in...', 'Sedang log masuk...'],
    'login.workerCode': ['Worker code', 'Kod pekerja'],
    'login.forgotPassword': ['Forgot password?', 'Lupa kata laluan?'],
    'login.noAccount': ["Don't have an account?", 'Tiada akaun?'],
    'login.register': ['Register', 'Daftar'],
    'login.roleBadge': [
      'Worker & Site Manager Login',
      'Log masuk Pekerja & Pengurus'
    ],
    'login.noWorkerAccount': [
      "Don't have a Worker account?  ",
      'Tiada akaun Pekerja?  '
    ],

    // ============ Dashboard ============
    'dash.title': ['Dashboard', 'Papan pemuka'],
    'dash.attendance': ['Attendance', 'Kehadiran'],
    'dash.present': ['Present', 'Hadir'],
    'dash.late': ['Late', 'Lewat'],
    'dash.absent': ['Absent', 'Tidak hadir'],
    'dash.totalWorkers': ['Total workers', 'Jumlah pekerja'],
    'dash.activeTasks': ['Active tasks', 'Tugasan aktif'],
    'dash.completedTasks': ['Completed tasks', 'Tugasan selesai'],
    'dash.pendingTasks': ['Pending tasks', 'Tugasan tertunda'],
    'dash.quickCheckIn': ['Quick check in', 'Daftar masuk pantas'],
    'dash.autoAssign': ['Auto assign tasks', 'Auto tugaskan'],
    'dash.checkIn': ['Check In', 'Daftar Masuk'],
    'dash.checkOut': ['Check out', 'Daftar keluar'],
    'dash.overview': ['Overview', 'Gambaran keseluruhan'],
    'dash.todayAttendance': ["Today's attendance", 'Kehadiran hari ini'],
    'dash.taskProgress': ['Task progress', 'Kemajuan tugasan'],
    'dash.notifications': ['Notifications', 'Notifikasi'],
    'dash.projects': ['Projects', 'Projek'],
    'dash.workers': ['Workers', 'Pekerja'],
    'dash.checkedInToday': ['Checked in today', 'Daftar masuk hari ini'],
    'dash.onSite': ['On Site', 'Di Tapak'],
    'dash.quickCheckin': ['Quick Check-in', 'Daftar Masuk Pantas'],
    'dash.checkinHint': [
      'Check in to record your site attendance',
      'Daftar masuk untuk merekod kehadiran tapak'
    ],
    'dash.noDueProjects': [
      'No upcoming due projects',
      'Tiada projek perlu disiapkan tidak lama lagi'
    ],
    'dash.weeklyAttendance': ['Weekly Attendance', 'Kehadiran Mingguan'],
    'dash.allProjectsCombined': [
      'All projects combined',
      'Semua projek digabungkan'
    ],
    'dash.viewAll': ['View All', 'Lihat Semua'],
    'dash.taskDistribution': ['Task Distribution', 'Taburan Tugasan'],
    'dash.allActiveProjects': ['All active projects', 'Semua projek aktif'],
    'dash.todayAttendanceRate': [
      'Today Attendance Rate',
      'Kadar Kehadiran Hari Ini'
    ],
    'dash.autoAssignTasks': ['Auto Assign Tasks', 'Tugasan Auto Berikan'],
    'dash.noAttendanceData': [
      'No attendance data this week yet',
      'Tiada data kehadiran minggu ini'
    ],
    'dash.noTaskData': ['No task data yet', 'Tiada data tugasan'],

    // ============ Tasks ============
    'tasks.title': ['Tasks', 'Tugasan'],
    'tasks.myTasks': ['My tasks', 'Tugasan saya'],
    'tasks.assignTask': ['Assign task', 'Tugaskan'],
    'tasks.autoAssign': ['Auto assign', 'Auto tugaskan'],
    'tasks.newTask': ['New task', 'Tugasan baharu'],
    'tasks.titleLabel': ['Task title', 'Tajuk tugasan'],
    'tasks.description': ['Description', 'Penerangan'],
    'tasks.priority': ['Priority', 'Keutamaan'],
    'tasks.deadline': ['Deadline', 'Tarikh akhir'],
    'tasks.high': ['High', 'Tinggi'],
    'tasks.medium': ['Medium', 'Sederhana'],
    'tasks.low': ['Low', 'Rendah'],
    'tasks.inProgress': ['In progress', 'Sedang berjalan'],
    'tasks.completed': ['Completed', 'Selesai'],
    'tasks.pending': ['Pending', 'Tertunda'],
    'tasks.overdue': ['Overdue', 'Lewat tempoh'],
    'tasks.searchHint': [
      'Search tasks by name...',
      'Cari tugasan mengikut nama...'
    ],
    'tasks.selectWorker': ['Select worker', 'Pilih pekerja'],
    'tasks.selectProject': ['Select project', 'Pilih projek'],
    'tasks.assign': ['Assign', 'Tugaskan'],
    'tasks.noTasks': ['No tasks yet', 'Tiada tugasan lagi'],
    'tasks.taskDetails': ['Task Details', 'Butiran Tugasan'],
    'tasks.progress': ['Progress', 'Kemajuan'],
    'tasks.dueDate': ['Due Date', 'Tarikh Akhir'],
    'tasks.noDueDate': ['No due date', 'Tiada tarikh akhir'],
    'tasks.unassigned': ['Unassigned', 'Tidak ditugaskan'],
    'tasks.assignedWorker': ['Assigned Worker', 'Pekerja Ditetapkan'],
    'tasks.noWorkerAssigned': [
      'No worker assigned yet',
      'Tiada pekerja ditetapkan lagi'
    ],
    'tasks.changeAssignment': ['Change Assignment', 'Tukar Tugasan'],
    'tasks.assignWorker': ['Assign Worker', 'Tugaskan Pekerja'],
    'tasks.assignWorkersTitle': ['Assign Worker(s)', 'Tugaskan Pekerja'],
    'tasks.allWorkers': ['All Workers', 'Semua Pekerja'],
    'tasks.saveAssignment': ['Save Assignment', 'Simpan Tugasan'],
    'tasks.unassign': ['Unassign', 'Nyah-tugaskan'],
    'tasks.generalWorker': ['General Worker', 'Pekerja Am'],
    'tasks.statusLabel': ['Status', 'Status'],
    'tasks.projectLabel': ['Project', 'Projek'],
    'tasks.dueUpdated': ['Due date updated', 'Tarikh akhir dikemas kini'],
    'tasks.dueFailed': [
      'Failed to update due date',
      'Gagal mengemas kini tarikh akhir'
    ],
    'tasks.statusUpdated': ['Status updated', 'Status dikemas kini'],
    'tasks.statusFailed': [
      'Failed to update status',
      'Gagal mengemas kini status'
    ],
    'tasks.confirmCompleteTitle': [
      'Mark task as completed?',
      'Tandakan tugasan sebagai selesai?'
    ],
    'tasks.confirmCompleteBody': [
      'This will move the task to completed. Continue?',
      'Ini akan menandakan tugasan sebagai selesai. Teruskan?'
    ],
    'tasks.assignFailed': ['Failed to assign', 'Gagal menugaskan'],
    'tasks.unassignAll': [
      'All workers unassigned',
      'Semua pekerja dinyah-tugaskan'
    ],
    'tasks.assignedCount': ['worker(s) assigned', 'pekerja ditugaskan'],
    'tasks.timeline': ['Timeline', 'Garis Masa'],
    'tasks.noTimeline': [
      'No status changes recorded yet',
      'Tiada perubahan status direkodkan lagi'
    ],
    'tasks.updateProgress': ['Update Progress', 'Kemas Kini Kemajuan'],
    'tasks.progressNoteHint': ['Note (optional)', 'Nota (pilihan)'],
    'tasks.saveProgress': ['Save Progress', 'Simpan Kemajuan'],
    'tasks.progressSaved': ['Progress updated', 'Kemajuan dikemas kini'],
    'tasks.progressSaveFailed': [
      'Failed to update progress',
      'Gagal mengemas kini kemajuan'
    ],
    'tasks.completionNoteLabel': ['Completion note', 'Nota penyiapan'],
    'tasks.completionNoteHint': [
      'Describe what was completed...',
      'Terangkan apa yang telah disiapkan...'
    ],
    'tasks.completionNoteRequired': [
      'Completion note is required',
      'Nota penyiapan diperlukan'
    ],
    'tasks.photoRequired': [
      'A site photo is required to complete this task',
      'Gambar di tapak diperlukan untuk menyelesaikan tugasan ini'
    ],
    'tasks.photoCancelled': [
      'Photo cancelled — the task was not completed',
      'Gambar dibatalkan — tugasan tidak diselesaikan'
    ],
    'tasks.photoFailed': [
      'Could not take the photo, please try again',
      'Tidak dapat mengambil gambar, sila cuba lagi'
    ],
    'tasks.completionPhoto': ['Completion photo', 'Gambar penyiapan'],
    'tasks.completionPhotoAt': ['Submitted at', 'Dihantar pada'],
    'tasks.completionPhotoMissing': [
      'No completion photo',
      'Tiada gambar penyiapan'
    ],
    'tasks.reopen': ['Reopen', 'Buka semula'],
    'tasks.reopenTitle': ['Reopen this task?', 'Buka semula tugasan ini?'],
    'tasks.reopenBody': [
      'The task will move back to active work and the reason is recorded in the task timeline.',
      'Tugasan akan kembali aktif dan sebabnya direkodkan dalam sejarah tugasan.'
    ],
    'tasks.reopenReasonLabel': ['Reason', 'Sebab'],
    'tasks.reopenReasonHint': [
      'e.g. Sign-off rejected, rework needed',
      'cth. Kelulusan ditolak, kerja perlu diulang'
    ],
    'tasks.reopenReasonRequired': [
      'A reason is required to reopen',
      'Sebab diperlukan untuk buka semula'
    ],
    'tasks.reopenTargetLabel': ['Move back to', 'Kembali ke'],
    'tasks.reopenDone': ['Task reopened', 'Tugasan dibuka semula'],
    'tasks.reopenFailed': [
      'Failed to reopen task',
      'Gagal membuka semula tugasan'
    ],
    'tasks.reopenManagerOnly': [
      'Only a manager can reopen a task',
      'Hanya pengurus boleh membuka semula tugasan'
    ],
    'tasks.noChange': ['No change', 'Tiada perubahan'],

    // ============ Attendance ============
    'att.title': ['Attendance', 'Kehadiran'],
    'att.checkIn': ['Check in', 'Daftar masuk'],
    'att.checkOut': ['Check out', 'Daftar keluar'],
    'att.breakTime': ['Break time', 'Masa rehat'],
    'att.selectProject': ['Select project', 'Pilih projek'],
    'att.checkInTime': ['Check in time', 'Masa daftar masuk'],
    'att.checkOutTime': ['Check out time', 'Masa daftar keluar'],
    'att.overtime': ['Overtime', 'Lebih masa'],
    'att.setTime': ['Set time', 'Tetapkan masa'],
    'att.workHours': ['Work hours', 'Waktu kerja'],
    'att.location': ['Location', 'Lokasi'],
    'att.recordAttendance': ['Record attendance', 'Rekod kehadiran'],
    'att.attendanceHistory': ['Attendance history', 'Sejarah kehadiran'],
    'att.teamOverview': ['Team Overview', 'Gambaran Pasukan'],
    'att.myCheckIn': ['My Check-in', 'Daftar Masuk Saya'],
    'att.searchWorker': ['Search worker name...', 'Cari nama pekerja...'],
    'att.noWorkers': ['No workers found', 'Tiada pekerja dijumpai'],
    'att.active': ['Active', 'Aktif'],
    'att.timeWindows': ['Attendance Time Windows', 'Tetingkap Masa Kehadiran'],
    'att.timeWindowsHint': [
      'Set when workers may check in / out and the break period. 24-hour HH:MM format.',
      'Tetapkan bila pekerja boleh daftar masuk / keluar dan tempoh rehat. Format 24 jam HH:MM.'
    ],
    'att.checkinWindow': ['Check-in Window', 'Tetingkap Daftar Masuk'],
    'att.checkoutWindow': ['Check-out Window', 'Tetingkap Daftar Keluar'],
    'att.breakWindow': ['Break (no check-in)', 'Rehat (tiada daftar masuk)'],
    'att.saveTimeWindows': ['Save Time Windows', 'Simpan Tetingkap Masa'],
    // Anti-fraud gates mirrored from the backend (mock GPS / ±50 m radius).
    'att.mockLocationBlocked': [
      'Mock location detected — turn off any fake-GPS app and try again.',
      'Lokasi palsu dikesan — matikan aplikasi GPS palsu dan cuba lagi.'
    ],
    'att.gpsAccuracyBlocked': [
      'GPS accuracy must be within 50 m. Move to an open area and try again.',
      'Ketepatan GPS mesti dalam 50 m. Pergi ke kawasan terbuka dan cuba lagi.'
    ],

    // ============ Projects ============
    'proj.title': ['Projects', 'Projek'],
    'proj.addProject': ['Add project', 'Tambah projek'],
    'proj.projectName': ['Project name', 'Nama projek'],
    'proj.location': ['Location', 'Lokasi'],
    'proj.startDate': ['Start date', 'Tarikh mula'],
    'proj.endDate': ['End date', 'Tarikh akhir'],
    'proj.budget': ['Budget', 'Belanjawan'],
    'proj.status': ['Status', 'Status'],
    'proj.ongoing': ['Ongoing', 'Sedang berjalan'],
    'proj.completed': ['Completed', 'Selesai'],
    'proj.onHold': ['On hold', 'Ditangguh'],
    'proj.gps': ['GPS', 'GPS'],
    'proj.enableGps': ['Enable GPS', 'Aktifkan GPS'],
    'proj.noProjects': ['No projects yet', 'Tiada projek lagi'],
    'proj.newProject': ['New Project', 'Projek Baharu'],
    'proj.projectNotFound': ['Project not found', 'Projek tidak dijumpai'],
    'proj.edit': ['Edit', 'Sunting'],
    'proj.overallCompletion': ['Overall Completion', 'Keseluruhan Kemajuan'],
    'proj.siteGeofence': ['Site Geofence', 'Geofence Tapak'],
    'proj.geofenceHint': [
      'Workers must be within {radius} m to check in',
      'Pekerja mesti berada dalam lingkungan {radius} m untuk daftar masuk'
    ],
    'proj.taskSummary': ['Task Summary', 'Ringkasan Tugasan'],

    // ============ Files ============
    'files.title': ['Files', 'Fail'],
    'files.deleteTitle': ['Delete File', 'Padam Fail'],
    'files.cancel': ['Cancel', 'Batal'],
    'files.delete': ['Delete', 'Padam'],
    'files.uploadTitle': ['Upload File', 'Muat Naik Fail'],
    'files.noProject': ['No project', 'Tiada projek'],
    'files.downloadOpen': ['Download & Open', 'Muat Turun & Buka'],
    'files.allProjects': ['All Projects', 'Semua Projek'],
    'files.noFiles': ['No files yet', 'Tiada fail lagi'],
    'files.upload': ['Upload', 'Muat naik'],
    'files.download': ['Download', 'Muat turun'],
    'files.uploadFile': ['Upload file', 'Muat naik fail'],
    'files.size': ['Size', 'Saiz'],
    'files.uploadedBy': ['Uploaded by', 'Dimuat naik oleh'],
    'files.cat.dailySitePhoto': ['Daily Site Photo', 'Foto Tapak Harian'],
    'files.cat.drawings': ['Drawings', 'Lukisan'],
    'files.cat.deliveryOrder': ['Delivery Order', 'Pesanan Penghantaran'],
    'files.cat.requestForInspection': [
      'Request for Inspection',
      'Permohonan Pemeriksaan'
    ],

    // ============ Profile ============
    'profile.title': ['Profile', 'Profil'],
    'profile.logout': ['Log out', 'Log keluar'],
    'profile.editProfile': ['Edit profile', 'Sunting profil'],
    'profile.phone': ['Phone', 'Telefon'],
    'profile.role': ['Role', 'Peranan'],
    'profile.email': ['Email', 'E-mel'],
    'profile.changePassword': ['Change password', 'Tukar kata laluan'],
    'profile.appSettings': ['App Settings', 'Tetapan Aplikasi'],
    'profile.logoutConfirm': [
      'Are you sure you want to log out?',
      'Adakah anda pasti mahu log keluar?'
    ],

    // ============ Notifications ============
    'notif.title': ['Notifications', 'Notifikasi'],
    'notif.settingsTitle': ['Notification Settings', 'Tetapan Notifikasi'],
    'notif.markAllRead': ['Mark all as read', 'Tandakan semua dibaca'],
    'notif.noNotifications': ['No notifications', 'Tiada notifikasi'],
    'notif.read': ['Read', 'Dibaca'],
    'notif.unread': ['Unread', 'Belum dibaca'],
    'notif.allCaughtUp': ["You're all caught up", 'Semuanya terkini'],
    'notif.settingsTooltip': ['Notification settings', 'Tetapan notifikasi'],
    'notif.settingsAttendance': ['Attendance', 'Kehadiran'],
    'notif.settingsTaskOverdue': ['Task Overdue', 'Tugasan Lewat'],
    'notif.settingsTaskAssigned': ['Task Assigned', 'Tugasan Diberikan'],
    'notif.settingsEmail': ['Email', 'E-mel'],
    'notif.settingsPush': ['Push', 'Push'],
    'notif.settingsLoadFallback': [
      'Could not load your saved settings, showing defaults. Saving will overwrite them.',
      'Tetapan tersimpan tidak dapat dimuatkan, memaparkan nilai lalai. Menyimpan akan menimpanya.',
    ],
    'notif.settingsSaved': [
      'Notification settings saved',
      'Tetapan notifikasi disimpan'
    ],
    'notif.settingsSaveFailed': ['Save failed', 'Gagal menyimpan'],

    // ============ Workers ============
    'workers.title': ['Workers', 'Pekerja'],
    'workers.addWorker': ['Add worker', 'Tambah pekerja'],
    'workers.fullName': ['Full Name', 'Nama Penuh'],
    'workers.fullNameHint': ['e.g. Ali Hassan', 'cth. Ali Hassan'],
    'workers.tradeRole': ['Skill level', 'Tahap kemahiran'],
    'workers.tradeRoleHint': [
      'Select general / semi skilled / skilled / foreman',
      'Pilih am / separuh mahir / mahir / mandor'
    ],
    'workers.phone': ['Phone', 'Telefon'],
    'workers.phoneHint': ['+60 12-345 6789', '+60 12-345 6789'],
    'workers.emailForLogin': ['Email (for login)', 'E-mel (untuk log masuk)'],
    'workers.emailHint': ['worker@example.com', 'pekerja@contoh.com'],
    'workers.password': ['Password', 'Kata laluan'],
    'workers.passwordHint': ['Min 8 chars', 'Min 8 aksara'],
    'workers.nameRequired': [
      "Enter the worker's name",
      'Masukkan nama pekerja'
    ],
    'workers.added': ['Worker added!', 'Pekerja ditambah!'],
    'workers.searchHint': [
      'Search workers by name or trade...',
      'Cari pekerja mengikut nama atau kemahiran...'
    ],
    'workers.noWorkersFound': ['No workers found', 'Tiada pekerja ditemui'],
    'workers.workerName': ['Worker name', 'Nama pekerja'],
    'workers.workerCode': ['Worker code', 'Kod pekerja'],
    'workers.role': ['Role', 'Peranan'],
    'workers.noWorkers': ['No workers yet', 'Tiada pekerja lagi'],
    'workers.register': ['Register worker', 'Daftar pekerja'],

    // ============ Worker pages ============
    'worker.dashboard': ['My Dashboard', 'Papan pemuka saya'],
    'worker.portal': ['BuildSmart Worker Portal', 'Portal Pekerja BuildSmart'],
    'worker.hoursToday': ['Hours worked today', 'Jam bekerja hari ini'],
    'worker.workHours': ['Work Hours', 'Waktu Bekerja'],
    'worker.breakNoCheckin': ['Break (no check-in)', 'Rehat (tiada check-in)'],
    'worker.anytime': ['Anytime', 'Bila-bila masa'],
    'worker.loadingTaskBoard': [
      'Loading task board...',
      'Memuatkan papan tugas...'
    ],
    'worker.noTasks': ['No tasks assigned yet', 'Tiada tugasan diberikan lagi'],
    'worker.noTasksHint': [
      'Your manager will assign tasks to your account.',
      'Pengurus anda akan menetapkan tugasan ke akaun anda.'
    ],
    'worker.tasks': ['My Tasks', 'Tugasan saya'],
    'worker.attendance': ['My Attendance', 'Kehadiran saya'],
    'worker.profile': ['My Profile', 'Profil saya'],
    'worker.reportSent': ['Report sent', 'Laporan dihantar'],
    'worker.todayReport': ["Today's report", 'Laporan hari ini'],

    // ============ Worker register ============
    'worker.register.title': ['Worker Registration', 'Pendaftaran Pekerja'],
    'worker.register.subtitle': [
      'Create your BuildSmart worker account',
      'Buat akaun pekerja BuildSmart anda'
    ],
    'worker.register.roleBadge': ['Worker Role Only', 'Peranan Pekerja Sahaja'],
    'worker.register.fullName': ['Full Name', 'Nama Penuh'],
    'worker.register.confirmPassword': [
      'Confirm Password',
      'Sahkan Kata Laluan'
    ],
    'worker.register.confirm': ['Confirm', 'Sahkan'],
    'worker.register.phone': ['Phone (required)', 'Telefon (wajib)'],
    'worker.register.ic': ['IC Number (required)', 'No. IC (wajib)'],
    'worker.register.trade': ['Skill Level', 'Tahap Kemahiran'],
    'worker.register.selectTrade': [
      'Select your skill level',
      'Pilih tahap kemahiran anda'
    ],
    'worker.register.submit': ['Create Worker Account', 'Buat Akaun Pekerja'],
    'worker.register.haveAccount': [
      'Already have an account?  ',
      'Sudah ada akaun?  '
    ],
    'worker.register.backToLogin': ['Back to Login', 'Kembali ke Log Masuk'],

    // ============ Manager ============
    'mgr.dashboard': ['Manager Dashboard', 'Papan pemuka pengurus'],
    'mgr.monitor': ['Monitor', 'Pemantauan'],
    'mgr.approve': ['Approve', 'Luluskan'],
    'mgr.reject': ['Reject', 'Tolak'],
    'mgr.pendingApproval': ['Pending approval', 'Menunggu kelulusan'],

    // ============ GPS ============
    'camera.confirmTitle': ['Open camera?', 'Buka kamera?'],
    'camera.selfieBody': [
      'Allow the camera to take an attendance selfie?',
      'Benarkan kamera untuk mengambil swafoto kehadiran?'
    ],
    'camera.evidenceBody': [
      'Allow the camera to take a photo for this record?',
      'Benarkan kamera untuk mengambil foto bagi rekod ini?'
    ],
    'camera.confirm': ['Allow and take photo', 'Benarkan dan ambil foto'],
    'camera.blockedTitle': ['Camera access blocked', 'Akses kamera disekat'],
    'camera.blockedBody': [
      'Allow camera access in the app settings, then try taking the photo again.',
      'Benarkan akses kamera dalam tetapan aplikasi, kemudian cuba ambil foto semula.'
    ],
    'camera.openSettings': ['Open app settings', 'Buka tetapan aplikasi'],
    'gps.enableTitle': ['Enable GPS', 'Aktifkan GPS'],
    'gps.enableBody': [
      'Turn on device location in settings, then return here and tap Retry.',
      'Aktifkan lokasi peranti dalam tetapan, kemudian kembali dan ketik Cuba semula.'
    ],
    'gps.openSettings': ['Open location settings', 'Buka tetapan lokasi'],
    'gps.allow': ['Allow', 'Benarkan'],
    'gps.later': ['Later', 'Nanti'],

    // ============ Project status / task operations ============
    'proj.markCompleted': ['Mark as completed', 'Tandakan selesai'],
    'proj.markCompletedDone': [
      'Project marked as completed',
      'Projek ditandakan sebagai selesai'
    ],
    'proj.markCompletedFailed': [
      'Failed to mark project completed',
      'Gagal menandakan projek selesai'
    ],
    'tasks.deleteConfirm': ['Delete this task?', 'Padam tugasan ini?'],
    'tasks.deleteConfirmBody': [
      'This permanently removes the task and its assignments.',
      'Tindakan ini memadam tugasan dan penugasan pekerjanya secara kekal.'
    ],
    'tasks.deleteSuccess': ['Task deleted', 'Tugasan dipadam'],
    'tasks.deleteFailed': ['Failed to delete task', 'Gagal memadam tugasan'],
    'tasks.autoAssignSameProject': [
      'Only match workers in this project',
      'Hanya padankan pekerja dalam projek ini'
    ],

    // ============ Navigation (beginner-friendly regroup) ============
    'nav.more': ['More', 'Lagi'],
    'nav.groupMain': ['CORE', 'TERAS'],
    'nav.groupMore': ['MORE TOOLS', 'ALAT LAIN'],
    'nav.moreTitle': ['More tools', 'Alat lain'],
    'nav.moreSub': [
      'Attendance, files and notifications in one place',
      'Kehadiran, fail dan notifikasi di satu tempat'
    ],
    'nav.hint.dashboard': [
      'Your key numbers at a glance',
      'Angka utama anda sekilas pandang'
    ],
    'nav.hint.projects': ['Track site projects', 'Pantau projek tapak'],
    'nav.hint.tasks': [
      'Assign and follow up work',
      'Tugaskan dan pantau kerja'
    ],
    'nav.hint.workers': ['Manage site workers', 'Urus pekerja tapak'],
    'nav.hint.attendance': [
      'Daily check-in records',
      'Rekod daftar masuk harian'
    ],
    'nav.hint.files': [
      'Drawings, photos and reports',
      'Lukisan, foto dan laporan'
    ],
    'nav.hint.notifications': ['Alerts and updates', 'Makluman dan kemas kini'],
    'nav.hint.profile': ['Your account settings', 'Tetapan akaun anda'],
    'nav.hint.settings': [
      'Language, theme, alerts and logout',
      'Bahasa, tema, makluman dan log keluar'
    ],

    // ============ Dashboard welcome / quick actions ============
    'dash.welcomeBack': ['Welcome back', 'Selamat kembali'],
    'dash.welcomeGuest': ['Welcome', 'Selamat datang'],
    'dash.welcomeHint': [
      'Your site at a glance. Pick a shortcut to get started.',
      'Ringkasan tapak anda. Pilih pintasan untuk mula.'
    ],
    'dash.goodMorning': ['Good morning', 'Selamat pagi'],
    'dash.goodAfternoon': ['Good afternoon', 'Selamat tengah hari'],
    'dash.goodEvening': ['Good evening', 'Selamat petang'],
    'dash.quickActions': ['Quick actions', 'Tindakan pantas'],
    'dash.actionAttendance': ['Attendance', 'Kehadiran'],
    'dash.actionNewTask': ['New task', 'Tugasan baharu'],
    'dash.actionNewWorker': ['Add worker', 'Tambah pekerja'],
    'dash.actionNotifications': ['Notifications', 'Notifikasi'],
    'dash.actionFiles': ['Files', 'Fail'],
    'dash.insightsTitle': ['More insights', 'Lebih banyak analisis'],
    'dash.insightsSub': [
      'Charts, project trend and upcoming deadlines',
      'Carta, trend projek dan tarikh akhir'
    ],
    'dash.tapToExpand': ['Tap to expand', 'Tekan untuk buka'],
    'dash.tasksTitle': ['Active tasks', 'Tugasan aktif'],
    'dash.productivityTitle': [
      'Overall productivity',
      'Produktiviti keseluruhan'
    ],

    // ============ Guided empty states ============
    'empty.projects.title': ['No projects yet', 'Belum ada projek'],
    'empty.projects.desc': [
      'Projects group your tasks, workers and files. Create your first project to get started.',
      'Projek mengumpulkan tugasan, pekerja dan fail anda. Cipta projek pertama untuk mula.'
    ],
    'empty.projects.action': ['Create first project', 'Cipta projek pertama'],
    'empty.tasks.title': ['No tasks yet', 'Belum ada tugasan'],
    'empty.tasks.desc': [
      'No tasks yet. Create a task and assign it to your site workers.',
      'Tiada tugasan lagi. Cipta tugasan dan berikan kepada pekerja tapak anda.'
    ],
    'empty.tasks.action': ['Create first task', 'Cipta tugasan pertama'],
    'empty.tasks.noMatch': [
      'No tasks match your filters',
      'Tiada tugasan sepadan dengan penapis'
    ],
    'empty.tasks.noMatchDesc': [
      'Try another keyword, or clear the filters to see everything again.',
      'Cuba kata kunci lain, atau kosongkan penapis untuk lihat semula semua.'
    ],
    'empty.clearFilters': ['Clear filters', 'Kosongkan penapis'],
    'empty.workers.title': ['No workers yet', 'Belum ada pekerja'],
    'empty.workers.desc': [
      'Add your site workers so you can assign tasks and track attendance.',
      'Tambah pekerja tapak supaya anda boleh berikan tugasan dan pantau kehadiran.'
    ],
    'empty.workers.action': ['Add first worker', 'Tambah pekerja pertama'],
    'empty.workers.noMatchDesc': [
      'Check the spelling, or clear the search to see every worker.',
      'Semak ejaan, atau kosongkan carian untuk lihat semua pekerja.'
    ],
    'empty.clearSearch': ['Clear search', 'Kosongkan carian'],
    'empty.files.title': ['No files yet', 'Belum ada fail'],
    'empty.files.desc': [
      'Upload drawings, site photos or reports to keep everything in one place.',
      'Muat naik lukisan, foto tapak atau laporan supaya semuanya di satu tempat.'
    ],
    'empty.files.action': ['Upload a file', 'Muat naik fail'],

    // ============ Worker shell navigation (beginner-friendly regroup) ============
    'wnav.dashboard': ['Home', 'Utama'],
    'wnav.tasks': ['Tasks', 'Tugasan'],
    'wnav.attendance': ['Attendance', 'Kehadiran'],
    'wnav.alerts': ['Alerts', 'Makluman'],
    'wnav.more': ['More', 'Lagi'],
    'wnav.profile': ['Profile', 'Profil'],
    'wnav.hint.dashboard': ['Today at a glance', 'Ringkasan hari ini'],
    'wnav.hint.tasks': ['Work assigned to you', 'Kerja untuk anda'],
    'wnav.hint.attendance': ['Clock in, clock out', 'Masuk dan keluar kerja'],
    'wnav.hint.alerts': ['Updates and messages', 'Kemas kini dan mesej'],
    'wnav.hint.profile': ['Your account settings', 'Tetapan akaun anda'],

    // ============ Worker dashboard (today's three things) ============
    'worker.todayThree': ["Today's three things", 'Tiga perkara hari ini'],
    'worker.todayThreeSub': [
      'Do these in order and you are done for the day.',
      'Lakukan ini mengikut urutan dan selesai untuk hari ini.'
    ],
    'worker.thingTasks': ["Today's tasks", 'Tugasan hari ini'],
    'worker.thingCheckIn': ['Clock in / clock out', 'Masuk / keluar kerja'],
    'worker.noTaskToday': [
      'Nothing assigned yet. Your manager will send work here.',
      'Belum ada tugasan. Pengurus anda akan hantar kerja di sini.'
    ],
    'worker.nextUp': ['Next up', 'Seterusnya'],
    'worker.viewAll': ['View all', 'Lihat semua'],
    'worker.kpiPending': ['To do', 'Belum siap'],
    'worker.kpiHours': ['Hours today', 'Jam hari ini'],
    'worker.kpiStatus': ['Today status', 'Status hari ini'],
    'worker.statusNotIn': ['Not checked in', 'Belum daftar masuk'],
    'worker.statusOnSite': ['On site', 'Di tapak'],
    'worker.statusDone': ['Checked out', 'Sudah keluar'],
    'worker.attDetails': ['Check-in details', 'Butiran daftar masuk'],
    'worker.attDetailsSub': [
      'Project, fences, windows and device',
      'Projek, pagar, waktu dan peranti'
    ],
    'worker.tasksSectionSub': [
      'Tap a task to open it and update progress',
      'Tekan tugasan untuk buka dan kemas kini kemajuan'
    ],
    'worker.emptyTasksTitle': ['No tasks yet', 'Belum ada tugasan'],
    'worker.emptyTasksDesc': [
      'Your work sections will appear here once the manager assigns them. Pull down to refresh.',
      'Bahagian kerja anda akan muncul di sini selepas pengurus menetapkannya. Tarik ke bawah untuk muat semula.'
    ],
    'worker.emptyTasksAction': ['Refresh now', 'Muat semula'],
    'worker.emptyAttTitle': [
      'No attendance yet today',
      'Belum ada kehadiran hari ini'
    ],
    'worker.emptyAttDesc': [
      'Clock in from the Home screen when you reach the site. Your record will show up here.',
      'Daftar masuk dari skrin Utama apabila tiba di tapak. Rekod anda akan muncul di sini.'
    ],
    'worker.emptyAttAction': ['Go to Home', 'Pergi ke Utama'],

    // ============ Project details tabs ============
    'proj.tabOverview': ['Overview', 'Gambaran'],
    'proj.tabTasks': ['Tasks', 'Tugasan'],
    'proj.tabAttendance': ['Attendance', 'Kehadiran'],
    'proj.tabCommonTasks': ['Common Tasks', 'Tugasan Biasa'],
    'proj.tabFiles': ['Files', 'Fail'],
    'proj.commonTemplates': ['Daily templates', 'Templat harian'],
    'proj.commonTemplatesSub': [
      'Daily jobs completed by workers',
      'Tugasan harian yang diselesaikan oleh pekerja'
    ],
    'proj.commonHistory': ['Daily completion log', 'Log penyiapan harian'],
    'proj.commonTaskFallback': ['Common task', 'Tugasan biasa'],
    'proj.commonInspection': [
      'Request for inspection',
      'Permohonan pemeriksaan'
    ],
    'proj.inspectionRoster': ['Inspection foremen', 'Pengurus pemeriksaan'],
    'proj.inspectionRosterSub': [
      'The selected foreman gets a Request for Inspection task every day',
      'Mandor yang dipilih menerima tugas pemeriksaan setiap hari'
    ],
    'proj.inspectionSelectHelp': [
      'Choose one foreman. They will join this project and keep their existing projects and tasks.',
      'Pilih seorang mandor. Mereka akan menyertai projek ini dan mengekalkan projek serta tugas sedia ada.'
    ],
    'proj.inspectionOneOnly': [
      'Only one foreman can be assigned. Choose one to replace the existing roster.',
      'Hanya seorang mandor boleh ditugaskan. Pilih seorang untuk menggantikan senarai sedia ada.'
    ],
    'proj.inspectionForemenList': ['Available foremen', 'Mandor tersedia'],
    'proj.inspectionLegacyNotice': [
      'Previously assigned workers with another skill level remain assigned. Remove them from the roster if needed.',
      'Pekerja terdahulu dengan tahap lain kekal ditugaskan. Keluarkan mereka dari senarai jika perlu.'
    ],
    'proj.inspectionSaveCount': ['Save Assignment', 'Simpan tugasan'],
    'proj.inspectionSuccessTitle': ['Success!', 'Berjaya!'],
    'proj.inspectionSaveError': [
      'Could not confirm the assignment. Please try again.',
      'Tidak dapat mengesahkan tugasan. Sila cuba lagi.'
    ],
    'proj.inspectionManage': ['Assign foremen', 'Tugaskan pengurus'],
    'proj.inspectionLoadFailed': [
      'Could not load inspection foremen',
      'Tidak dapat memuatkan pengurus pemeriksaan'
    ],
    'proj.inspectionRosterEmpty': [
      'No foreman on the roster yet',
      'Belum ada pengurus dalam senarai'
    ],
    'proj.inspectionSheetTitle': ['Inspection foremen', 'Pengurus pemeriksaan'],
    'proj.inspectionNoForemen': [
      'No foremen available. Add or update a worker with Foreman skill first.',
      'Tiada mandor tersedia. Tambah atau kemas kini pekerja dengan kemahiran Mandor.'
    ],
    'proj.inspectionSave': ['Save', 'Simpan'],
    'proj.inspectionCancel': ['Cancel', 'Batal'],
    'proj.inspectionSaved': [
      'Inspection roster saved',
      'Senarai pemeriksaan disimpan'
    ],
    'proj.emptyAttendanceTitle': [
      'No attendance records today',
      'Tiada rekod kehadiran hari ini'
    ],
    'proj.emptyAttendanceDesc': [
      'Check-ins will appear here once workers arrive on site.',
      'Daftar masuk akan muncul apabila pekerja tiba di tapak.'
    ],
    'proj.emptyCommonTitle': [
      'No common task records',
      'Tiada rekod tugasan biasa'
    ],
    'proj.emptyCommonDesc': [
      'Daily jobs and their completion log will appear here.',
      'Tugasan harian dan log penyiapan akan dipaparkan di sini.'
    ],
    'proj.emptyFilesTitle': ['No files uploaded', 'Tiada fail dimuat naik'],
    'proj.emptyFilesDesc': [
      'Photos and documents uploaded for this project will appear here.',
      'Gambar dan dokumen projek akan dipaparkan di sini.'
    ],
  };

  /// Chinese copy for the redesigned surfaces.
  ///
  /// The two-column [_dict] keeps EN/BM (existing requirement); Chinese is kept
  /// in a parallel map so untranslated keys fall back to English instead of
  /// blocking the build. Any new key added for the beginner-friendly UI must be
  /// added here as well.
  static const Map<String, String> _zh = {
    'camera.confirmTitle': '打开相机？',
    'camera.selfieBody': '是否同意打开相机拍摄考勤自拍？',
    'camera.evidenceBody': '是否同意打开相机为此记录拍照？',
    'camera.confirm': '同意并拍照',
    'camera.blockedTitle': '相机权限已被禁用',
    'camera.blockedBody': '请在应用设置中允许相机权限，然后重新拍照。',
    'camera.openSettings': '打开应用设置',
    'gps.enableTitle': '开启 GPS',
    'gps.enableBody': '请在设置中开启设备定位，然后返回这里点击重试。',
    'gps.openSettings': '打开定位设置',
    'gps.later': '稍后',
    // Notifications (rewritten page, reports/issues removed)
    'notif.title': '通知',
    'notif.settingsTitle': '通知设置',
    'notif.markAllRead': '全部标为已读',
    'notif.noNotifications': '暂无通知',
    'notif.allCaughtUp': '已全部看完',
    'notif.read': '已读',
    'notif.unread': '未读',
    'notif.settingsTooltip': '通知设置',
    'notif.settingsAttendance': '考勤',
    'notif.settingsTaskOverdue': '任务逾期',
    'notif.settingsTaskAssigned': '任务分配',
    'notif.settingsEmail': '邮件',
    'notif.settingsPush': '推送',
    'notif.settingsLoadFallback': '无法读取已保存的设置，当前显示默认值。保存将覆盖原设置。',
    'notif.settingsSaved': '通知设置已保存',
    'notif.settingsSaveFailed': '保存失败',
    // Trade levels (four-level picker, see lib/constants/trade_levels.dart)
    'workers.tradeRole': '技能等级',
    'workers.tradeRoleHint': '选择 普工 / 半熟练工 / 熟练工 / 工头',
    'worker.register.trade': '技能等级',
    'worker.register.selectTrade': '选择你的技能等级',
    // Login / register
    'login.email': '邮箱',
    'login.password': '密码',
    'login.showPassword': '显示密码',
    'login.hidePassword': '隐藏密码',
    // Navigation
    'nav.more': '更多',
    'nav.groupMain': '核心功能',
    'nav.groupMore': '更多工具',
    'nav.moreTitle': '更多工具',
    'nav.moreSub': '考勤、文件与通知都收在这里',
    'nav.hint.dashboard': '一眼看清关键数据',
    'nav.hint.projects': '管理工地项目',
    'nav.hint.tasks': '分配并跟进任务',
    'nav.hint.workers': '管理现场工人',
    'nav.hint.attendance': '每日签到记录',
    'nav.hint.files': '图纸、照片与报告',
    'nav.hint.notifications': '提醒与更新',
    'nav.hint.profile': '账号设置',
    'nav.hint.settings': '语言、主题、通知与退出登录',
    // Dashboard
    'dash.welcomeBack': '欢迎回来',
    'dash.welcomeGuest': '欢迎',
    'dash.welcomeHint': '这里是你工地的概览，选一个快捷入口开始吧。',
    'dash.goodMorning': '早上好',
    'dash.goodAfternoon': '下午好',
    'dash.goodEvening': '晚上好',
    'dash.quickActions': '快捷操作',
    'dash.actionAttendance': '考勤',
    'dash.actionNewTask': '新建任务',
    'dash.actionNewWorker': '添加工人',
    'dash.actionNotifications': '通知',
    'dash.actionFiles': '文件',
    'dash.insightsTitle': '更多洞察',
    'dash.insightsSub': '图表、项目趋势与即将到期',
    'dash.tapToExpand': '点击展开',
    'dash.tasksTitle': '进行中任务',
    'dash.productivityTitle': '整体生产率',
    'dash.todayAttendanceRate': '今日出勤率',
    'dash.quickCheckin': '快速签到',
    'dash.quickCheckIn': '快速签到',
    'dash.onSite': '在岗',
    'dash.noDueProjects': '暂无即将到期的项目',
    'dash.weeklyAttendance': '每周出勤',
    'dash.allProjectsCombined': '全部项目汇总',
    'dash.taskDistribution': '任务分布',
    'dash.allActiveProjects': '全部进行中项目',
    'dash.title': '仪表盘',
    // Empty states
    'empty.projects.title': '还没有项目',
    'empty.projects.desc': '项目会把任务、工人和文件归到一起。先建一个项目就能开始。',
    'empty.projects.action': '创建第一个项目',
    'empty.tasks.title': '还没有任务',
    'empty.tasks.desc': '还没有任务。建一个任务并分配给现场工人即可。',
    'empty.tasks.action': '创建第一个任务',
    'empty.tasks.noMatch': '没有符合筛选条件的任务',
    'empty.tasks.noMatchDesc': '换个关键词，或清空筛选看看全部任务。',
    'empty.clearFilters': '清空筛选',
    'empty.workers.title': '还没有工人',
    'empty.workers.desc': '添加工人后即可分配任务并跟踪考勤。',
    'empty.workers.action': '添加第一个工人',
    'empty.workers.noMatchDesc': '检查一下拼写，或清空搜索查看全部工人。',
    'empty.clearSearch': '清空搜索',
    'empty.files.title': '还没有文件',
    'empty.files.desc': '上传图纸、现场照片或报告，所有资料集中在一处。',
    'empty.files.action': '上传文件',
    // Common list-page labels used on the redesigned screens
    'proj.noProjects': '还没有项目',
    'proj.newProject': '新建项目',
    'tasks.photoRequired': '完成任务必须拍摄现场照片',
    'tasks.photoCancelled': '已取消拍照，任务未标记完成',
    'tasks.photoFailed': '拍照失败，请重试',
    'tasks.completionPhoto': '完成照片',
    'tasks.completionPhotoAt': '提交时间',
    'tasks.completionPhotoMissing': '暂无完成照片',
    'tasks.noTasks': '还没有任务',
    'tasks.newTask': '新建任务',
    'workers.noWorkers': '还没有工人',
    'workers.noWorkersFound': '没有找到工人',
    'workers.addWorker': '添加工人',
    'files.noFiles': '还没有文件',
    'files.cat.dailySitePhoto': '现场每日照片',
    'files.cat.drawings': '图纸',
    'files.cat.deliveryOrder': '送货单',
    'files.cat.requestForInspection': '检验申请',
    'common.retry': '重试',

    // ============ 加载失败态 ============
    'fail.offline.title': '网络未连接',
    'fail.offline.desc': '请检查 Wi-Fi 或移动数据，然后点击重试。',
    'fail.timeout.title': '服务器响应超时',
    'fail.timeout.desc': '工地网络可能较慢，请稍后重试。',
    'fail.server.title': '服务器出错',
    'fail.server.desc': '服务器未能完成本次请求。可点击重试，若持续失败请联系经理。',
    'fail.unknown.title': '加载失败',
    'fail.unknown.desc': '加载数据时出现问题，请重试。',
    'common.loading': '加载中…',
    // Worker shell navigation
    'wnav.dashboard': '首页',
    'wnav.tasks': '任务',
    'wnav.attendance': '考勤',
    'wnav.alerts': '提醒',
    'wnav.more': '更多',
    'wnav.profile': '个人资料',
    'wnav.hint.dashboard': '今日概览',
    'wnav.hint.tasks': '分配给你的工作',
    'wnav.hint.attendance': '上班打卡、下班打卡',
    'wnav.hint.alerts': '更新与消息',
    'wnav.hint.profile': '账号设置',
    // Worker dashboard
    'worker.todayThree': '今天要做的三件事',
    'worker.todayThreeSub': '按顺序做完这三步，今天就算完成了。',
    'worker.thingTasks': '今日任务',
    'worker.thingCheckIn': '打卡上下班',
    'worker.noTaskToday': '暂时没有分配任务，经理分配后会显示在这里。',
    'worker.nextUp': '接下来',
    'worker.viewAll': '查看全部',
    'worker.kpiPending': '待完成',
    'worker.kpiHours': '今日工时',
    'worker.kpiStatus': '今日状态',
    'worker.statusNotIn': '未打卡',
    'worker.statusOnSite': '在岗',
    'worker.statusDone': '已下班',
    'worker.attDetails': '打卡详情',
    'worker.attDetailsSub': '项目、打卡范围、时间段与设备',
    'worker.tasksSectionSub': '点击任务可打开并更新进度',
    'worker.emptyTasksTitle': '还没有任务',
    'worker.emptyTasksDesc': '经理分配工作内容后，这里就会出现你的任务。下拉可刷新。',
    'worker.emptyTasksAction': '立即刷新',
    'worker.emptyAttTitle': '今天还没有考勤记录',
    'worker.emptyAttDesc': '到达工地后，在「首页」完成打卡，记录就会显示在这里。',
    'worker.emptyAttAction': '回到首页',

    'proj.tabOverview': '概览',
    'proj.tabTasks': '任务',
    'proj.tabAttendance': '考勤',
    'proj.tabCommonTasks': '固定任务',
    'proj.tabFiles': '文件',
    'proj.commonTemplates': '每日固定模板',
    'proj.commonTemplatesSub': '工人每天完成的工作',
    'proj.commonHistory': '每日完成记录',
    'proj.commonTaskFallback': '日常任务',
    'proj.commonInspection': '检验申请',
    'proj.inspectionRoster': '检验工头名单',
    'proj.inspectionRosterSub': '已选择的工头每天会收到一条“检验申请”任务',
    'proj.inspectionSelectHelp': '请选择一位工头。所选工头会加入此项目，并保留原有项目和任务。',
    'proj.inspectionOneOnly': '只能指派一位工头，请选择一位以替换现有名单。',
    'proj.inspectionForemenList': '可选工头',
    'proj.inspectionLegacyNotice': '之前已指派的其他技能等级工人仍保留在名单中；如有需要，请从名单移除。',
    'proj.inspectionSaveCount': '保存分配',
    'proj.inspectionSuccessTitle': '成功！',
    'proj.inspectionSaveError': '无法确认分配是否保存，请重试。',
    'proj.inspectionManage': '指派工头',
    'proj.inspectionLoadFailed': '无法加载检验工头',
    'proj.inspectionRosterEmpty': '尚未指定工头',
    'proj.inspectionSheetTitle': '检验工头名单',
    'proj.inspectionNoForemen': '暂无可选工头，请先添加工人或将其技能等级设为工头。',
    'proj.inspectionSave': '保存',
    'proj.inspectionCancel': '取消',
    'proj.inspectionSaved': '检验名单已保存',
    'proj.emptyAttendanceTitle': '今天还没有考勤记录',
    'proj.emptyAttendanceDesc': '工人到岗打卡后，记录会显示在这里。',
    'proj.emptyCommonTitle': '还没有固定任务记录',
    'proj.emptyCommonDesc': '每日工作与完成记录会显示在这里。',
    'proj.emptyFilesTitle': '还没有上传文件',
    'proj.emptyFilesDesc': '本项目上传的照片与文档会显示在这里。',
    // Anti-fraud gates mirrored from the backend (mock GPS / ±50 m radius).
    'att.mockLocationBlocked': '检测到模拟定位 —— 请关闭伪造 GPS 应用后重试。',
    'att.gpsAccuracyBlocked': 'GPS 精度需在 50 米以内 —— 请到开阔处后重试。',
  };

  /// Look up a string by key for the current language (en / zh / ms).
  /// Falls back to English when the key or translation is missing.
  static String t(String key) {
    final v = _dict[key];
    if (v == null || v.isEmpty) return key;
    switch (AppSettings.lang.value) {
      case 'ms':
        return v.length > 1 ? v[1] : v[0];
      case 'zh':
        return _zh[key] ?? v[0];
      default:
        return v[0];
    }
  }
}
