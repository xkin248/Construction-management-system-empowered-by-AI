import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

import '../services/api_service.dart';
import '../services/app_settings.dart';
import '../services/fcm_service.dart';
import '../services/token_storage.dart';
import '../theme/app_theme.dart';
import '../theme/responsive.dart';
import '../widgets/app_button.dart';
import 'home_shell.dart';
import 'worker_home_shell.dart';
import 'worker_register_page.dart';

/// Sign-in screen, rebuilt to the current UI reference sheet.
///
/// Visual contract taken from the reference image: light canvas, orange brand
/// tile, one white card, a Worker / Supervisor switch, two fields with a
/// show/hide password toggle, one orange fill primary action, a quiet
/// "Forgot Password?" link and a bordered register action.
///
/// Behaviour contract taken from BuildSmart_Button_Click_UI_Specification.md §4:
///  - the Login button shows `Logging in…` while the request is in flight and
///    rejects a second tap (no duplicate submissions),
///  - success is announced only after the backend answers, then routes by the
///    role the backend returns,
///  - every failure has its own readable sentence: missing fields, wrong
///    credentials, disabled account, network down,
///  - a failed sign-in NEVER reveals whether the email / Worker ID exists.
class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

enum _LoginRole { worker, supervisor }

class _LoginPageState extends State<LoginPage> {
  final _email = TextEditingController();
  final _pwd = TextEditingController();
  final _pwdFocus = FocusNode();

  bool _busy = false;
  bool _obscure = true;
  _LoginRole _role = _LoginRole.worker;
  String? _formError;

  @override
  void initState() {
    super.initState();
    AppColors.darkMode.addListener(_onThemeChanged);
  }

  void _onThemeChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    AppColors.darkMode.removeListener(_onThemeChanged);
    _email.dispose();
    _pwd.dispose();
    _pwdFocus.dispose();
    super.dispose();
  }

  // ── actions ──────────────────────────────────────────────────────────────

  Future<void> _login() async {
    if (_busy) return;
    final id = _email.text.trim();
    final pwd = _pwd.text;

    // Required-field check first: the spec wants one plain sentence, not three
    // field-level red labels.
    if (id.isEmpty || pwd.isEmpty) {
      setState(() => _formError = AppSettings.t(
            id.isEmpty && pwd.isEmpty
                ? 'Enter your email or Worker ID and your password.'
                : (id.isEmpty
                    ? 'Enter your email or Worker ID.'
                    : 'Enter your password.'),
            id.isEmpty && pwd.isEmpty
                ? '请输入邮箱/工号和密码。'
                : (id.isEmpty ? '请输入邮箱或工号。' : '请输入密码。'),
            id.isEmpty && pwd.isEmpty
                ? 'Masukkan e-mel atau ID pekerja dan kata laluan.'
                : (id.isEmpty
                    ? 'Masukkan e-mel atau ID pekerja.'
                    : 'Masukkan kata laluan.'),
          ));
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _formError = null;
    });

    try {
      final r = await ApiService().login(a: id, p: pwd);

      await TokenStorage.saveToken(r['access_token']);
      final userType = (r['user_type'] ?? 'supervisor').toString();
      final user = Map<String, dynamic>.from(r['user'] ?? {});
      final role = user['role']?.toString().toLowerCase() ?? '';
      await TokenStorage.saveUserMeta(
        userType: userType,
        role: role,
        workerId: user['worker_id'] as int?,
        supervisorId: user['supervisor_id'] as int?,
        projectId: user['project_id'] as int?,
      );
      ApiService().ut(r['access_token']);
      // FCM must be initialised before its token can be read.  Do this only
      // after a successful authenticated login so the OS notification prompt
      // is connected to a clear user action.
      unawaited(FcmService.setup());

      if (!mounted) return;

      // Route on what the backend says, not on the switch above — the switch is
      // a signpost only, the account decides the role.
      final isWorker = userType.toLowerCase() == 'worker' || role == 'worker';
      setState(() => _busy = false);
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(
            builder: (_) =>
                isWorker ? const WorkerHomeShell() : const HomeShell()),
        (_) => false,
      );
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        // 401 and 400 collapse into one message so the screen can't be used to
        // probe which emails exist.
        _formError = readableError(e);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _formError = readableError(e);
      });
    }
  }

  /* Legacy supervisor-only password-reset guidance, replaced by email OTP.
  Future<void> _legacyForgotPasswordInfo() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.bgCard,
        shape: RoundedRectangleBorder(borderRadius: AppRadius.rSheet),
        title: Text(
          AppSettings.t('Reset password', '重置密码', 'Set semula kata laluan'),
          style: GoogleFonts.inter(
              fontSize: 17, fontWeight: FontWeight.w900, color: AppColors.navy),
        ),
        content: Text(
          AppSettings.t(
            'Site accounts are issued and reset by your supervisor or project admin. '
            'Contact them to get a new password, then sign in again.',
            '工地账号由监理或项目管理员发放与重置。请联系他们获取新密码后重新登录。',
            'Akaun tapak dikeluarkan dan diset semula oleh penyelia atau pentadbir projek anda. '
            'Hubungi mereka untuk kata laluan baharu, kemudian log masuk semula.',
          ),
          style: GoogleFonts.inter(
              fontSize: 13.5, height: 1.45, color: AppColors.textSecondary),
        ),
        actions: [
          AppButton(
            label: AppSettings.t('Got it', '知道了', 'Faham'),
            expand: false,
            height: 44,
            onPressed: () => Navigator.of(ctx).pop(),
          ),
        ],
      ),
    );
  }

  // ── build ────────────────────────────────────────────────────────────────

  */

  Future<void> _forgotPassword() async {
    final email = TextEditingController(text: _email.text.trim());
    final otp = TextEditingController();
    final password = TextEditingController();
    final confirmation = TextEditingController();
    try {
      await showDialog<void>(
        context: context,
        builder: (ctx) {
          var sending = false;
          var resetting = false;
          var codeSent = false;
          var obscure = true;
          return StatefulBuilder(builder: (ctx, setDialogState) {
            Future<void> sendOtp() async {
              if (email.text.trim().isEmpty) {
                toast(AppSettings.t('Enter your account email first',
                    '请先输入账号邮箱', 'Masukkan e-mel akaun dahulu'));
                return;
              }
              setDialogState(() => sending = true);
              try {
                await ApiService().requestPasswordResetOtp(email.text);
                if (!ctx.mounted) return;
                setDialogState(() => codeSent = true);
                toast(AppSettings.t(
                  'If this email is registered, a code has been sent.',
                  '如果该邮箱已注册，验证码已发送。',
                  'Jika e-mel ini didaftarkan, kod telah dihantar.',
                ));
              } on DioException catch (e) {
                toast(e.message ??
                    AppSettings.t('Unable to send verification code', '无法发送验证码',
                        'Tidak dapat menghantar kod pengesahan'));
              } finally {
                if (ctx.mounted) setDialogState(() => sending = false);
              }
            }

            Future<void> reset() async {
              if (!codeSent || otp.text.length != 6) {
                toast(AppSettings.t('Enter the 6-digit verification code',
                    '请输入 6 位验证码', 'Masukkan kod pengesahan 6 digit'));
                return;
              }
              if (password.text.length < 6) {
                toast(AppSettings.t(
                    'New password must be at least 6 characters',
                    '新密码至少需要 6 个字符',
                    'Kata laluan baharu mesti sekurang-kurangnya 6 aksara'));
                return;
              }
              if (password.text != confirmation.text) {
                toast(AppSettings.t('Passwords do not match', '两次密码不一致',
                    'Kata laluan tidak sepadan'));
                return;
              }
              setDialogState(() => resetting = true);
              try {
                await ApiService().resetPassword(
                  email: email.text,
                  otpCode: otp.text,
                  password: password.text,
                );
                if (!ctx.mounted) return;
                Navigator.of(ctx).pop();
                toast(AppSettings.t(
                  'Password reset. You can now sign in.',
                  '密码已重置，现在可以登录。',
                  'Kata laluan telah ditetapkan semula. Anda kini boleh log masuk.',
                ));
              } on DioException catch (e) {
                toast(e.message ??
                    AppSettings.t('Unable to reset password', '无法重置密码',
                        'Tidak dapat menetapkan semula kata laluan'));
              } finally {
                if (ctx.mounted) setDialogState(() => resetting = false);
              }
            }

            return AlertDialog(
              backgroundColor: AppColors.bgCard,
              shape: RoundedRectangleBorder(borderRadius: AppRadius.rSheet),
              title: Text(
                AppSettings.t(
                    'Reset password', '重置密码', 'Set semula kata laluan'),
                style: GoogleFonts.inter(
                    fontSize: 17,
                    fontWeight: FontWeight.w900,
                    color: AppColors.navy),
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      AppSettings.t(
                        'Request a one-time code by email, then use it to choose a new password.',
                        '先通过邮箱申请一次性验证码，再用它设置新密码。',
                        'Minta kod sekali guna melalui e-mel, kemudian gunakannya untuk kata laluan baharu.',
                      ),
                      style: GoogleFonts.inter(
                          fontSize: 13.5,
                          height: 1.45,
                          color: AppColors.textSecondary),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: email,
                      enabled: !resetting,
                      keyboardType: TextInputType.emailAddress,
                      autocorrect: false,
                      decoration: _inputDeco(
                              hint: 'name@site.com', icon: Icons.email_outlined)
                          .copyWith(
                        labelText: AppSettings.t(
                            'Account email', '账号邮箱', 'E-mel akaun'),
                      ),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: (sending || resetting) ? null : sendOtp,
                      icon: sending
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.mark_email_read_outlined,
                              size: 18),
                      label: Text(AppSettings.t(
                        codeSent ? 'Resend code' : 'Send verification code',
                        codeSent ? '重新发送验证码' : '发送验证码',
                        codeSent
                            ? 'Hantar semula kod'
                            : 'Hantar kod pengesahan',
                      )),
                    ),
                    if (codeSent) ...[
                      const SizedBox(height: 14),
                      TextField(
                        controller: otp,
                        enabled: !resetting,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(6)
                        ],
                        decoration: _inputDeco(
                                hint: '6-digit code',
                                icon: Icons.password_outlined)
                            .copyWith(
                          labelText: AppSettings.t(
                              'Verification code', '验证码', 'Kod pengesahan'),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: password,
                        enabled: !resetting,
                        obscureText: obscure,
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: _inputDeco(
                                hint: '••••••••',
                                icon: Icons.lock_outline_rounded)
                            .copyWith(
                          labelText: AppSettings.t(
                              'New password', '新密码', 'Kata laluan baharu'),
                          suffix: IconButton(
                            onPressed: () =>
                                setDialogState(() => obscure = !obscure),
                            icon: Icon(obscure
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: confirmation,
                        enabled: !resetting,
                        obscureText: obscure,
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: _inputDeco(
                                hint: '••••••••',
                                icon: Icons.lock_outline_rounded)
                            .copyWith(
                          labelText: AppSettings.t('Confirm new password',
                              '确认新密码', 'Sahkan kata laluan baharu'),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: resetting ? null : () => Navigator.of(ctx).pop(),
                  child: Text(AppSettings.t('Cancel', '取消', 'Batal')),
                ),
                if (codeSent)
                  AppButton(
                    label: AppSettings.t(
                        'Reset password', '重置密码', 'Set semula kata laluan'),
                    loadingLabel: AppSettings.t(
                        'Resetting...', '重置中...', 'Menetapkan semula...'),
                    loading: resetting,
                    expand: false,
                    height: 44,
                    onPressed: reset,
                  ),
              ],
            );
          });
        },
      );
    } finally {
      email.dispose();
      otp.dispose();
      password.dispose();
      confirmation.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= AppBreakpoints.phone;

    return Scaffold(
      backgroundColor: AppColors.bgMain,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding:
                EdgeInsets.symmetric(horizontal: wide ? 24 : 18, vertical: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _brandHeader(),
                  const SizedBox(height: 22),
                  _card(wide),
                  const SizedBox(height: 18),
                  _footer(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _brandHeader() {
    return Column(
      children: [
        Container(
          width: 60,
          height: 60,
          decoration: BoxDecoration(
            color: AppColors.accentSolid,
            borderRadius: BorderRadius.circular(18),
            boxShadow:
                AppShadows.accent(AppColors.accentSolid, alpha: 0.32, blur: 18),
          ),
          child: Icon(Icons.apartment_rounded,
              size: 32, color: AppColors.accentInk),
        ),
        const SizedBox(height: 14),
        Text(
          'BuildSmart',
          style: GoogleFonts.inter(
            fontSize: 26,
            fontWeight: FontWeight.w900,
            letterSpacing: -0.6,
            color: AppColors.navy,
          ),
        ),
        const SizedBox(height: 5),
        Text(
          AppSettings.t(
            'Construction workforce & site management',
            '建筑工人与工地管理',
            'Pengurusan tenaga kerja & tapak bina',
          ),
          textAlign: TextAlign.center,
          style: GoogleFonts.inter(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppColors.textMuted),
        ),
      ],
    );
  }

  Widget _card(bool wide) {
    return Container(
      padding: EdgeInsets.all(wide ? 20 : 16),
      decoration: BoxDecoration(
        color: AppColors.bgCard,
        borderRadius: AppRadius.rXl,
        border: Border.all(color: AppColors.border),
        boxShadow: AppShadows.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            AppSettings.t('Sign in', '登录', 'Log masuk'),
            style: GoogleFonts.inter(
                fontSize: 18,
                fontWeight: FontWeight.w900,
                color: AppColors.textPrimary),
          ),
          const SizedBox(height: 14),
          _roleSwitch(),
          const SizedBox(height: 16),
          _label(AppSettings.t(
              'Email or Worker ID', '邮箱或工号', 'E-mel atau ID pekerja')),
          const SizedBox(height: 6),
          TextField(
            controller: _email,
            enabled: !_busy,
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.next,
            autocorrect: false,
            onSubmitted: (_) => _pwdFocus.requestFocus(),
            style: GoogleFonts.inter(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary),
            decoration: _inputDeco(
              hint: _role == _LoginRole.worker
                  ? 'e.g. 1001 or name@site.com'
                  : 'name@site.com',
              icon: Icons.badge_outlined,
            ),
          ),
          const SizedBox(height: 14),
          _label(AppSettings.t('Password', '密码', 'Kata laluan')),
          const SizedBox(height: 6),
          TextField(
            controller: _pwd,
            focusNode: _pwdFocus,
            enabled: !_busy,
            obscureText: _obscure,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _login(),
            style: GoogleFonts.inter(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary),
            decoration: _inputDeco(
              hint: '••••••••',
              icon: Icons.lock_outline_rounded,
              suffix: IconButton(
                onPressed: () => setState(() => _obscure = !_obscure),
                tooltip: _obscure
                    ? AppSettings.t(
                        'Show password', '显示密码', 'Tunjuk kata laluan')
                    : AppSettings.t(
                        'Hide password', '隐藏密码', 'Sembunyi kata laluan'),
                icon: Icon(
                  _obscure
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 20,
                  color: AppColors.textMuted,
                ),
              ),
            ),
          ),
          if (_formError != null) ...[
            const SizedBox(height: 12),
            AppErrorBanner(message: _formError!),
          ],
          const SizedBox(height: 16),
          AppButton(
            label: AppSettings.t('Login', '登录', 'Log masuk'),
            loadingLabel:
                AppSettings.t('Logging in…', '登录中…', 'Sedang log masuk…'),
            loading: _busy,
            height: 54,
            icon: Icons.login_rounded,
            onPressed: _login,
          ),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: _busy ? null : _forgotPassword,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                minimumSize: const Size(0, 36),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                AppSettings.t('Forgot Password?', '忘记密码？', 'Lupa kata laluan?'),
                style: GoogleFonts.inter(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: AppColors.accentSolid,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: Divider(color: AppColors.border)),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Text(
                AppSettings.t('New here?', '还没有账号？', 'Baru di sini?'),
                style: GoogleFonts.inter(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textMuted),
              ),
            ),
            Expanded(child: Divider(color: AppColors.border)),
          ]),
          const SizedBox(height: 12),
          AppButton(
            label: AppSettings.t(
                'Register as worker', '注册工人账号', 'Daftar sebagai pekerja'),
            tone: AppButtonTone.secondary,
            height: 50,
            icon: Icons.person_add_alt_1_outlined,
            onPressed: _busy
                ? null
                : () => Navigator.of(context).push(
                      MaterialPageRoute(
                          builder: (_) => const WorkerRegisterPage()),
                    ),
          ),
        ],
      ),
    );
  }

  Widget _roleSwitch() {
    Widget tab(_LoginRole r, String label, IconData icon) {
      final active = _role == r;
      return Expanded(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _busy ? null : () => setState(() => _role = r),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            height: 44,
            decoration: BoxDecoration(
              color: active ? AppColors.accentSolid : AppColors.transparent,
              borderRadius: AppRadius.rBtn,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon,
                    size: 17,
                    color:
                        active ? AppColors.onAccent : AppColors.textSecondary),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: GoogleFonts.inter(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color:
                        active ? AppColors.onAccent : AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: AppColors.bgMain,
            borderRadius: AppRadius.rBtn,
            border: Border.all(color: AppColors.border),
          ),
          child: Row(children: [
            tab(_LoginRole.worker, AppSettings.t('Worker', '工人', 'Pekerja'),
                Icons.engineering_outlined),
            tab(
                _LoginRole.supervisor,
                AppSettings.t('Supervisor', '监理', 'Penyelia'),
                Icons.supervisor_account_outlined),
          ]),
        ),
        const SizedBox(height: 6),
        Text(
          AppSettings.t(
            'Your account decides the role — this switch only labels the form.',
            '实际角色由账号决定，此处仅用于标识登录身份。',
            'Akaun anda menentukan peranan — suis ini hanya melabel borang.',
          ),
          style: GoogleFonts.inter(
              fontSize: 11, height: 1.3, color: AppColors.textMuted),
        ),
      ],
    );
  }

  Widget _footer() {
    return Column(
      children: [
        Text(
          AppSettings.t(
            'Site data stays on your project. Sign out on shared devices.',
            '工地数据仅限本项目可见，共用设备请及时退出。',
            'Data tapak terhad kepada projek anda. Log keluar pada peranti kongsi.',
          ),
          textAlign: TextAlign.center,
          style: GoogleFonts.inter(
              fontSize: 11.5, color: AppColors.textMuted, height: 1.3),
        ),
      ],
    );
  }

  Widget _label(String text) => Text(
        text,
        style: GoogleFonts.inter(
            fontSize: 12.5,
            fontWeight: FontWeight.w800,
            color: AppColors.textSecondary),
      );

  InputDecoration _inputDeco({
    required String hint,
    required IconData icon,
    Widget? suffix,
  }) {
    return InputDecoration(
      hintText: hint,
      hintStyle: GoogleFonts.inter(
          fontSize: 14,
          fontWeight: FontWeight.w500,
          color: AppColors.textMuted),
      prefixIcon: Icon(icon, size: 19, color: AppColors.textMuted),
      suffixIcon: suffix,
      filled: true,
      fillColor: AppColors.bgMain,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      border: OutlineInputBorder(
          borderRadius: AppRadius.bInput,
          borderSide: BorderSide(color: AppColors.border)),
      enabledBorder: OutlineInputBorder(
          borderRadius: AppRadius.bInput,
          borderSide: BorderSide(color: AppColors.border)),
      focusedBorder: OutlineInputBorder(
          borderRadius: AppRadius.bInput,
          borderSide: BorderSide(color: AppColors.accentSolid, width: 1.6)),
      disabledBorder: OutlineInputBorder(
          borderRadius: AppRadius.bInput,
          borderSide: BorderSide(color: AppColors.border)),
    );
  }
}
