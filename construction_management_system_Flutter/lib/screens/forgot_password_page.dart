import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

import '../services/api_service.dart';
import '../services/app_settings.dart';
import '../theme/app_theme.dart';
import '../theme/responsive.dart';
import '../widgets/app_button.dart';

/// Two-step password recovery, matching the flow the product owner described:
///
///  step 1 — type the account email (the same string used at sign-in) and ask
///           the backend to send a one-time code;
///  step 2 — type that code plus the new password twice to finish the reset.
///
/// The two steps are separate screens inside one page so the system back
/// gesture walks the user backwards (step 2 → step 1 → sign-in) instead of
/// closing the whole flow, and so a mistyped code never loses the email that
/// requested it.
///
/// The reset code is issued and verified by the backend
/// (`/auth/otp/password-reset/request` and `/auth/password/reset`); the page
/// holds no secret of its own.
class ForgotPasswordPage extends StatefulWidget {
  const ForgotPasswordPage(
      {super.key, this.initialEmail = '', this.requestCode});

  /// Email already typed on the sign-in form. Only pre-fills the field — the
  /// user may still correct it before a code is requested.
  final String initialEmail;

  /// Allows widget tests to control when the send request completes.
  @visibleForTesting
  final Future<void> Function(String email)? requestCode;

  @override
  State<ForgotPasswordPage> createState() => _ForgotPasswordPageState();
}

class _ForgotPasswordPageState extends State<ForgotPasswordPage> {
  late final TextEditingController _email =
      TextEditingController(text: widget.initialEmail.trim());
  final _otp = TextEditingController();
  final _password = TextEditingController();
  final _confirmation = TextEditingController();

  /// 1 = ask for the code, 2 = enter code + new password.
  int _step = 1;

  bool _sending = false;
  bool _resetting = false;
  bool _obscure = true;
  String? _error;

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
    _otp.dispose();
    _password.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  // ── actions ──────────────────────────────────────────────────────────────

  /// Step 1 → step 2: request the code for the typed account.
  Future<void> _requestCode({bool resend = false}) async {
    if (_sending || _resetting) return;
    final email = _email.text.trim();
    if (email.isEmpty || !email.contains('@')) {
      setState(() => _error = AppSettings.t(
            'Enter the email address you sign in with.',
            '请输入你登录时使用的邮箱地址。',
            'Masukkan alamat e-mel yang anda gunakan untuk log masuk.',
          ));
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await (widget.requestCode ?? ApiService().requestPasswordResetOtp)(email);
      if (!mounted) return;
      setState(() {
        _sending = false;
        _step = 2;
        // A fresh code is a fresh attempt: never carry the old digits forward.
        _otp.clear();
        _password.clear();
        _confirmation.clear();
      });
      toast(AppSettings.t(
        resend
            ? 'A new code has been sent if this email is registered.'
            : 'Code sent if this email is registered.',
        resend ? '如果该邮箱已注册，新的验证码已发送。' : '如果该邮箱已注册，验证码已发送。',
        resend
            ? 'Kod baharu dihantar jika e-mel ini didaftarkan.'
            : 'Kod dihantar jika e-mel ini didaftarkan.',
      ));
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = readableError(e);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = readableError(e);
      });
    }
  }

  /// Step 2: verify the code and store the new password.
  Future<void> _resetPassword() async {
    if (_resetting || _sending) return;
    if (_otp.text.length != 6) {
      setState(() => _error = AppSettings.t(
            'Enter the 6-digit code from the email.',
            '请输入邮件里的 6 位验证码。',
            'Masukkan kod 6 digit daripada e-mel.',
          ));
      return;
    }
    if (_password.text.length < 6) {
      setState(() => _error = AppSettings.t(
            'The new password needs at least 6 characters.',
            '新密码至少需要 6 个字符。',
            'Kata laluan baharu perlu sekurang-kurangnya 6 aksara.',
          ));
      return;
    }
    if (_password.text != _confirmation.text) {
      setState(() => _error = AppSettings.t(
            'The two passwords do not match.',
            '两次输入的密码不一致。',
            'Kedua-dua kata laluan tidak sepadan.',
          ));
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _resetting = true;
      _error = null;
    });
    try {
      await ApiService().resetPassword(
        email: _email.text.trim(),
        otpCode: _otp.text,
        password: _password.text,
      );
      if (!mounted) return;
      // Hand the email back so the sign-in form is already filled in.
      Navigator.of(context).pop(_email.text.trim());
      toast(AppSettings.t(
        'Password reset. You can sign in now.',
        '密码已重置，现在可以登录。',
        'Kata laluan ditetapkan semula. Anda kini boleh log masuk.',
      ));
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _resetting = false;
        _error = readableError(e);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _resetting = false;
        _error = readableError(e);
      });
    }
  }

  /// Back arrow / system back: step 2 returns to step 1, step 1 leaves.
  void _back() {
    if (_step == 2) {
      setState(() {
        _step = 1;
        _error = null;
        _otp.clear();
        _password.clear();
        _confirmation.clear();
      });
      return;
    }
    Navigator.of(context).maybePop();
  }

  // ── build ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= AppBreakpoints.phone;

    return PopScope<Object?>(
      canPop: _step == 1,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _step == 2) _back();
      },
      child: Scaffold(
        backgroundColor: AppColors.bgMain,
        appBar: AppBar(
          backgroundColor: AppColors.bgMain,
          elevation: 0,
          scrolledUnderElevation: 0,
          leading: IconButton(
            tooltip: AppSettings.t('Back', '返回', 'Kembali'),
            onPressed: (_resetting || _sending) ? null : _back,
            icon: Icon(Icons.arrow_back_rounded, color: AppColors.navy),
          ),
          title: Text(
            AppSettings.t('Reset password', '重置密码', 'Set semula kata laluan'),
            style: GoogleFonts.inter(
                fontSize: 16,
                fontWeight: FontWeight.w900,
                color: AppColors.textPrimary),
          ),
        ),
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: EdgeInsets.symmetric(
                  horizontal: wide ? 24 : 18, vertical: 20),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _stepHeader(),
                    const SizedBox(height: 16),
                    _card(wide),
                    const SizedBox(height: 16),
                    _footer(),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _stepHeader() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _step == 1
              ? AppSettings.t(
                  'Step 1 of 2', '第 1 步 / 共 2 步', 'Langkah 1 daripada 2')
              : AppSettings.t(
                  'Step 2 of 2', '第 2 步 / 共 2 步', 'Langkah 2 daripada 2'),
          style: GoogleFonts.inter(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.4,
              color: AppColors.accentSolidDark),
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: AppRadius.rPill,
          child: LinearProgressIndicator(
            value: _step == 1 ? 0.5 : 1,
            minHeight: 5,
            backgroundColor: AppColors.border,
            valueColor: AlwaysStoppedAnimation<Color>(AppColors.accentSolid),
          ),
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
        children: _step == 1 ? _stepOneBody() : _stepTwoBody(),
      ),
    );
  }

  // ── step 1: account email ────────────────────────────────────────────────

  List<Widget> _stepOneBody() {
    return [
      Text(
        AppSettings.t(
          'Enter the email address you sign in with. We send a one-time code to it.',
          '输入你登录时使用的邮箱，我们会向该邮箱发送一次性验证码。',
          'Masukkan e-mel yang anda gunakan untuk log masuk. Kami hantar kod sekali guna ke sana.',
        ),
        style: GoogleFonts.inter(
            fontSize: 13.5, height: 1.45, color: AppColors.textSecondary),
      ),
      const SizedBox(height: 16),
      _label(AppSettings.t('Email', '邮箱', 'E-mel')),
      const SizedBox(height: 6),
      TextField(
        controller: _email,
        enabled: !_sending,
        keyboardType: TextInputType.emailAddress,
        textInputAction: TextInputAction.done,
        autocorrect: false,
        autofocus: widget.initialEmail.trim().isEmpty,
        onSubmitted: (_) => _requestCode(),
        style: GoogleFonts.inter(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary),
        decoration: _deco(hint: 'name@site.com', icon: Icons.email_outlined),
      ),
      if (_error != null) ...[
        const SizedBox(height: 12),
        AppErrorBanner(message: _error!),
      ],
      const SizedBox(height: 18),
      AppButton(
        label: AppSettings.t(
            'Send verification code', '发送验证码', 'Hantar kod pengesahan'),
        loadingLabel: AppSettings.t('Sending…', '发送中…', 'Menghantar…'),
        loading: _sending,
        height: 52,
        icon: Icons.mark_email_read_outlined,
        onPressed: _requestCode,
      ),
    ];
  }

  // ── step 2: code + new password twice ────────────────────────────────────

  List<Widget> _stepTwoBody() {
    final canEnterPassword = _otp.text.length == 6 && !_sending && !_resetting;
    return [
      Text(
        AppSettings.t(
          'Enter the code sent to ${_email.text.trim()}, then choose a new password.',
          '输入发送到 ${_email.text.trim()} 的验证码，然后设置新密码。',
          'Masukkan kod yang dihantar ke ${_email.text.trim()}, kemudian pilih kata laluan baharu.',
        ),
        style: GoogleFonts.inter(
            fontSize: 13.5, height: 1.45, color: AppColors.textSecondary),
      ),
      const SizedBox(height: 16),
      Text(
        AppSettings.t(
          'First enter the 6-digit code from your email. It will be verified when you reset your password.',
          '请先输入邮件里的 6 位验证码。提交重置时系统会验证验证码。',
          'Masukkan dahulu kod 6 digit daripada e-mel. Kod akan disahkan apabila anda menetapkan semula kata laluan.',
        ),
        style:
            GoogleFonts.inter(fontSize: 12.5, color: AppColors.textSecondary),
      ),
      const SizedBox(height: 16),
      _label(AppSettings.t('Verification code', '验证码', 'Kod pengesahan')),
      const SizedBox(height: 6),
      TextField(
        controller: _otp,
        enabled: !_resetting && !_sending,
        onChanged: (_) => setState(() {}),
        keyboardType: TextInputType.number,
        textInputAction: TextInputAction.next,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(6),
        ],
        style: GoogleFonts.inter(
            fontSize: 17,
            fontWeight: FontWeight.w800,
            letterSpacing: 4,
            color: AppColors.textPrimary),
        decoration: _deco(hint: '123456', icon: Icons.password_outlined),
      ),
      const SizedBox(height: 8),
      Align(
        alignment: Alignment.centerRight,
        child: TextButton(
          onPressed: (_resetting || _sending)
              ? null
              : () => _requestCode(resend: true),
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            minimumSize: const Size(0, 36),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          child: Text(
            AppSettings.t('Resend code', '重新发送验证码', 'Hantar semula kod'),
            style: GoogleFonts.inter(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: AppColors.accentSolid),
          ),
        ),
      ),
      const SizedBox(height: 6),
      _label(AppSettings.t('New password', '新密码', 'Kata laluan baharu')),
      const SizedBox(height: 6),
      TextField(
        controller: _password,
        enabled: canEnterPassword,
        obscureText: _obscure,
        autocorrect: false,
        enableSuggestions: false,
        textInputAction: TextInputAction.next,
        style: GoogleFonts.inter(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary),
        decoration: _deco(
          hint: '••••••••',
          icon: Icons.lock_outline_rounded,
          suffix: IconButton(
            onPressed: canEnterPassword
                ? () => setState(() => _obscure = !_obscure)
                : null,
            tooltip: _obscure
                ? AppSettings.t('Show password', '显示密码', 'Tunjuk kata laluan')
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
      const SizedBox(height: 14),
      _label(AppSettings.t(
          'Confirm new password', '确认新密码', 'Sahkan kata laluan baharu')),
      const SizedBox(height: 6),
      TextField(
        controller: _confirmation,
        enabled: canEnterPassword,
        obscureText: _obscure,
        autocorrect: false,
        enableSuggestions: false,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _resetPassword(),
        style: GoogleFonts.inter(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary),
        decoration: _deco(hint: '••••••••', icon: Icons.lock_outline_rounded),
      ),
      if (_error != null) ...[
        const SizedBox(height: 12),
        AppErrorBanner(message: _error!),
      ],
      const SizedBox(height: 18),
      AppButton(
        label:
            AppSettings.t('Reset password', '重置密码', 'Set semula kata laluan'),
        loadingLabel: AppSettings.t('Resetting…', '重置中…', 'Menetapkan semula…'),
        loading: _resetting,
        height: 52,
        icon: Icons.check_rounded,
        onPressed: canEnterPassword ? _resetPassword : null,
      ),
    ];
  }

  Widget _footer() {
    return Text(
      AppSettings.t(
        'The code expires shortly and can be used once. Signing in again is required after a reset.',
        '验证码短时有效且只能使用一次；重置后需要重新登录。',
        'Kod tamat tempoh dengan cepat dan hanya boleh digunakan sekali. Anda perlu log masuk semula selepas set semula.',
      ),
      textAlign: TextAlign.center,
      style: GoogleFonts.inter(
          fontSize: 11.5, color: AppColors.textMuted, height: 1.3),
    );
  }

  Widget _label(String text) => Text(
        text,
        style: GoogleFonts.inter(
            fontSize: 12.5,
            fontWeight: FontWeight.w800,
            color: AppColors.textSecondary),
      );

  InputDecoration _deco({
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
