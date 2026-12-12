import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:dio/dio.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_theme.dart';
import '../services/api_service.dart';
import '../l10n/app_strings.dart';
import '../services/app_settings.dart';
import '../constants/trade_levels.dart';
import '../constants/specialties.dart';
import 'login_page.dart';

class WorkerRegisterPage extends StatefulWidget {
  const WorkerRegisterPage({super.key});
  @override
  State<WorkerRegisterPage> createState() => _WorkerRegisterPageState();
}

class _WorkerRegisterPageState extends State<WorkerRegisterPage>
    with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _invite = TextEditingController();
  final _email = TextEditingController();
  final _otp = TextEditingController();
  final _pwd = TextEditingController();
  final _pwd2 = TextEditingController();
  final _phone = TextEditingController();
  final _ic = TextEditingController();

  // FocusNodes for keyboard "next" action chaining
  final _inviteFocus = FocusNode();
  final _emailFocus = FocusNode();
  final _otpFocus = FocusNode();
  final _pwdFocus = FocusNode();
  final _pwd2Focus = FocusNode();
  final _phoneFocus = FocusNode();
  final _icFocus = FocusNode();

  String? _selectedSkill;
  // Multi-select specialties; "None" is offered to every registrant and stays
  // mutually exclusive with the real trades.
  final _specialties = <String>{};
  bool ld = false, obscure = true, obscure2 = true;
  bool _otpSending = false, _otpRequested = false;
  String? _otpEmail;

  // Nullable + lazy getter: never create a ticker from a deactivated element
  // (e.g. dispose() running before the controller was ever used).
  AnimationController? _animCtrl;
  AnimationController get _anim => _animCtrl ??= AnimationController(
      vsync: this, duration: const Duration(milliseconds: 550));
  late final Animation<double> _fade =
      CurvedAnimation(parent: _anim, curve: Curves.easeOut);
  late final Animation<Offset> _slide = Tween<Offset>(
    begin: const Offset(0, 0.10),
    end: Offset.zero,
  ).animate(CurvedAnimation(parent: _anim, curve: Curves.easeOutCubic));

  // Four skill levels only (see lib/constants/trade_levels.dart). The value
  // sent to the backend is the lowercase level name; the label is localised.
  static List<TradeLevel> get _skillOptions => TradeLevels.all;

  @override
  void initState() {
    super.initState();
    _anim.forward();
  }

  @override
  void dispose() {
    _name.dispose();
    _invite.dispose();
    _email.dispose();
    _otp.dispose();
    _pwd.dispose();
    _pwd2.dispose();
    _phone.dispose();
    _ic.dispose();
    _inviteFocus.dispose();
    _emailFocus.dispose();
    _otpFocus.dispose();
    _pwdFocus.dispose();
    _pwd2Focus.dispose();
    _phoneFocus.dispose();
    _icFocus.dispose();
    _animCtrl?.dispose();
    _animCtrl = null;
    super.dispose();
  }

  Future<void> _sendOtp() async {
    final email = _email.text.trim();
    if (email.isEmpty) {
      toast(AppSettings.t(
          'Enter your email first', '请先输入邮箱', 'Masukkan e-mel dahulu'));
      return;
    }
    setState(() => _otpSending = true);
    try {
      await ApiService().requestRegistrationOtp(email);
      if (!mounted) return;
      setState(() {
        _otpRequested = true;
        _otpEmail = email.toLowerCase();
      });
      toast(AppSettings.t(
        'Verification code sent. Check your email.',
        '验证码已发送，请查看邮箱。',
        'Kod pengesahan telah dihantar. Sila semak e-mel anda.',
      ));
      _otpFocus.requestFocus();
    } on DioException catch (e) {
      toast(e.message ??
          AppSettings.t('Unable to send verification code', '无法发送验证码',
              'Tidak dapat menghantar kod pengesahan'));
    } finally {
      if (mounted) setState(() => _otpSending = false);
    }
  }

  Future<void> _register() async {
    // All fields are required — no optional fields on this form.
    if (_name.text.trim().isEmpty) {
      toast('Please enter your full name');
      return;
    }
    if (_email.text.trim().isEmpty) {
      toast('Please enter your email');
      return;
    }
    if (_invite.text.trim().isEmpty) {
      toast(AppSettings.t(
        'Enter the project invitation code from your site supervisor',
        '请输入现场主管提供的项目邀请码',
        'Masukkan kod jemputan projek daripada penyelia tapak',
      ));
      return;
    }
    if (!_otpRequested ||
        _otpEmail != _email.text.trim().toLowerCase() ||
        _otp.text.length != 6) {
      toast(AppSettings.t(
        'Request and enter the 6-digit email verification code',
        '请申请并输入 6 位邮箱验证码',
        'Minta dan masukkan kod pengesahan e-mel 6 digit',
      ));
      return;
    }
    if (_pwd.text.isEmpty || _pwd.text.length < 6) {
      toast('Password must be at least 6 characters');
      return;
    }
    if (_pwd.text != _pwd2.text) {
      toast('Passwords do not match');
      return;
    }
    if (_phone.text.trim().isEmpty) {
      toast('Please enter your phone number');
      return;
    }
    if (_ic.text.trim().isEmpty) {
      toast('Please enter your IC number');
      return;
    }
    if (_selectedSkill == null || _selectedSkill!.isEmpty) {
      toast(AppSettings.t('Please select your skill level', '请选择技能等级',
          'Sila pilih tahap kemahiran anda'));
      return;
    }

    setState(() => ld = true);
    try {
      await ApiService().registerWorker(
        name: _name.text.trim(),
        email: _email.text.trim(),
        password: _pwd.text,
        inviteCode: _invite.text,
        otpCode: _otp.text,
        phone: _phone.text.trim(),
        icNumber: _ic.text.trim(),
        trade: _selectedSkill,
        specialties: _specialties.toList(),
      );
      toast('✅ Worker account registered! You can now log in.');
      if (!mounted) return;
      Navigator.pushReplacement(
          context, MaterialPageRoute(builder: (_) => const LoginPage()));
    } on DioException catch (e) {
      toast(e.message ?? 'Registration failed');
    } finally {
      if (mounted) setState(() => ld = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: AppColors.darkBg,
        body: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                AppColors.authBgTop,
                AppColors.authBgMid,
                AppColors.authBgBottom
              ],
            ),
          ),
          child: SafeArea(
            child: Stack(
              children: [
                LayoutBuilder(builder: (ctx, constraints) {
                  final isNarrow = constraints.maxWidth < 400;
                  final hPad = isNarrow ? 16.0 : 24.0;
                  final cardPad = isNarrow ? 20.0 : 28.0;

                  return SingleChildScrollView(
                    padding:
                        EdgeInsets.symmetric(horizontal: hPad, vertical: 24),
                    child: FadeTransition(
                      opacity: _fade,
                      child: SlideTransition(
                        position: _slide,
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 480),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                // ── Brand Header ──
                                Container(
                                  width: 60,
                                  height: 60,
                                  decoration: BoxDecoration(
                                    color: AppColors.green,
                                    borderRadius: AppRadius.rMd,
                                    boxShadow: [
                                      BoxShadow(
                                        color: AppColors.green
                                            .withValues(alpha: 0.35),
                                        blurRadius: 20,
                                        offset: const Offset(0, 6),
                                      ),
                                    ],
                                  ),
                                  child: const Center(
                                    child: Icon(Icons.badge_rounded,
                                        color: AppColors.onAccent, size: 30),
                                  ),
                                ),
                                const SizedBox(height: 16),
                                Text(AppStrings.t('worker.register.title'),
                                    style: GoogleFonts.inter(
                                        fontSize: 24,
                                        fontWeight: FontWeight.w800,
                                        color: AppColors.onAccent)),
                                const SizedBox(height: 4),
                                Text(AppStrings.t('worker.register.subtitle'),
                                    textAlign: TextAlign.center,
                                    style: GoogleFonts.inter(
                                        fontSize: 13,
                                        color: AppColors.darkTextMuted)),
                                const SizedBox(height: 24),

                                // ── Card ──
                                Container(
                                  padding: EdgeInsets.all(cardPad),
                                  decoration: BoxDecoration(
                                    color: AppColors.darkSurface,
                                    borderRadius: AppRadius.rMd,
                                    border:
                                        Border.all(color: AppColors.darkBorder),
                                    boxShadow: [
                                      BoxShadow(
                                        color: AppColors.scrim,
                                        blurRadius: 32,
                                        offset: const Offset(0, 8),
                                      ),
                                    ],
                                  ),
                                  child: Form(
                                    key: _formKey,
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        // Role badge
                                        Center(
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 12, vertical: 4),
                                            decoration: BoxDecoration(
                                              color: AppColors.green
                                                  .withValues(alpha: 0.15),
                                              borderRadius: AppRadius.rMd,
                                              border: Border.all(
                                                  color: AppColors.green
                                                      .withValues(alpha: 0.3)),
                                            ),
                                            child: Text(
                                                AppStrings.t(
                                                    'worker.register.roleBadge'),
                                                style: GoogleFonts.inter(
                                                    fontSize: 13,
                                                    color: AppColors.green,
                                                    fontWeight:
                                                        FontWeight.w700)),
                                          ),
                                        ),
                                        const SizedBox(height: 24),

                                        // ── Full Name ──
                                        _label(AppStrings.t(
                                            'worker.register.fullName')),
                                        const SizedBox(height: 8),
                                        _field(
                                          controller: _name,
                                          hint: 'e.g. Ahmad Bin Osman',
                                          textInputAction: TextInputAction.next,
                                          onSubmitted: (_) =>
                                              FocusScope.of(context)
                                                  .requestFocus(_inviteFocus),
                                        ),
                                        const SizedBox(height: 16),

                                        // ── Project invitation ──
                                        _label(AppSettings.t(
                                            'Project invitation code',
                                            '项目邀请码',
                                            'Kod jemputan projek')),
                                        const SizedBox(height: 8),
                                        _field(
                                          controller: _invite,
                                          focusNode: _inviteFocus,
                                          hint: 'e.g. A1B2C3D4E5F6G7H8',
                                          textCapitalization:
                                              TextCapitalization.characters,
                                          textInputAction: TextInputAction.next,
                                          onSubmitted: (_) =>
                                              FocusScope.of(context)
                                                  .requestFocus(_emailFocus),
                                        ),
                                        const SizedBox(height: 16),

                                        // ── Email ──
                                        _label(AppStrings.t('login.email')),
                                        const SizedBox(height: 8),
                                        _field(
                                          controller: _email,
                                          focusNode: _emailFocus,
                                          hint: 'you@buildsmart.my',
                                          keyboardType:
                                              TextInputType.emailAddress,
                                          textInputAction: TextInputAction.next,
                                          onSubmitted: (_) =>
                                              FocusScope.of(context)
                                                  .requestFocus(_pwdFocus),
                                        ),
                                        const SizedBox(height: 8),
                                        SizedBox(
                                          height: 46,
                                          child: OutlinedButton.icon(
                                            onPressed: (ld || _otpSending)
                                                ? null
                                                : _sendOtp,
                                            icon: _otpSending
                                                ? const SizedBox(
                                                    width: 16,
                                                    height: 16,
                                                    child:
                                                        CircularProgressIndicator(
                                                            strokeWidth: 2),
                                                  )
                                                : const Icon(
                                                    Icons
                                                        .mark_email_read_outlined,
                                                    size: 18),
                                            label: Text(AppSettings.t(
                                              _otpRequested
                                                  ? 'Resend email OTP'
                                                  : 'Send email OTP',
                                              _otpRequested
                                                  ? '重新发送邮箱验证码'
                                                  : '发送邮箱验证码',
                                              _otpRequested
                                                  ? 'Hantar semula OTP e-mel'
                                                  : 'Hantar OTP e-mel',
                                            )),
                                          ),
                                        ),
                                        if (_otpRequested) ...[
                                          const SizedBox(height: 12),
                                          _label(AppSettings.t(
                                              'Email verification code',
                                              '邮箱验证码',
                                              'Kod pengesahan e-mel')),
                                          const SizedBox(height: 8),
                                          _field(
                                            controller: _otp,
                                            focusNode: _otpFocus,
                                            hint: '6-digit code',
                                            keyboardType: TextInputType.number,
                                            textInputAction:
                                                TextInputAction.next,
                                            inputFormatters: [
                                              FilteringTextInputFormatter
                                                  .digitsOnly,
                                              LengthLimitingTextInputFormatter(
                                                  6)
                                            ],
                                            onSubmitted: (_) =>
                                                FocusScope.of(context)
                                                    .requestFocus(_pwdFocus),
                                          ),
                                        ],
                                        const SizedBox(height: 16),

                                        // ── Password + Confirm (stacked on narrow, side-by-side on wide) ──
                                        isNarrow
                                            ? Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                    _label(AppStrings.t(
                                                        'login.password')),
                                                    const SizedBox(height: 8),
                                                    _pwdField(
                                                      controller: _pwd,
                                                      focusNode: _pwdFocus,
                                                      hint: 'Min 6 characters',
                                                      obscure: obscure,
                                                      onToggle: () => setState(
                                                          () => obscure =
                                                              !obscure),
                                                      nextFocus: _pwd2Focus,
                                                    ),
                                                    const SizedBox(height: 16),
                                                    _label(AppStrings.t(
                                                        'worker.register.confirmPassword')),
                                                    const SizedBox(height: 8),
                                                    _pwdField(
                                                      controller: _pwd2,
                                                      focusNode: _pwd2Focus,
                                                      hint: 'Repeat password',
                                                      obscure: obscure2,
                                                      onToggle: () => setState(
                                                          () => obscure2 =
                                                              !obscure2),
                                                      nextFocus: _phoneFocus,
                                                    ),
                                                  ])
                                            : Row(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                    Expanded(
                                                        child: Column(
                                                            crossAxisAlignment:
                                                                CrossAxisAlignment
                                                                    .start,
                                                            children: [
                                                          _label(AppStrings.t(
                                                              'login.password')),
                                                          const SizedBox(
                                                              height: 8),
                                                          _pwdField(
                                                            controller: _pwd,
                                                            focusNode:
                                                                _pwdFocus,
                                                            hint:
                                                                'Min 6 characters',
                                                            obscure: obscure,
                                                            onToggle: () =>
                                                                setState(() =>
                                                                    obscure =
                                                                        !obscure),
                                                            nextFocus:
                                                                _pwd2Focus,
                                                          ),
                                                        ])),
                                                    const SizedBox(width: 12),
                                                    Expanded(
                                                        child: Column(
                                                            crossAxisAlignment:
                                                                CrossAxisAlignment
                                                                    .start,
                                                            children: [
                                                          _label(AppStrings.t(
                                                              'worker.register.confirmPassword')),
                                                          const SizedBox(
                                                              height: 8),
                                                          _pwdField(
                                                            controller: _pwd2,
                                                            focusNode:
                                                                _pwd2Focus,
                                                            hint:
                                                                'Repeat password',
                                                            obscure: obscure2,
                                                            onToggle: () =>
                                                                setState(() =>
                                                                    obscure2 =
                                                                        !obscure2),
                                                            nextFocus:
                                                                _phoneFocus,
                                                          ),
                                                        ])),
                                                  ]),
                                        const SizedBox(height: 16),

                                        // ── Phone + IC (stacked on narrow) ──
                                        isNarrow
                                            ? Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                    _label(AppStrings.t(
                                                        'worker.register.phone')),
                                                    const SizedBox(height: 8),
                                                    _field(
                                                      controller: _phone,
                                                      focusNode: _phoneFocus,
                                                      hint: '+60 1X-XXX XXXX',
                                                      keyboardType:
                                                          TextInputType.phone,
                                                      textInputAction:
                                                          TextInputAction.next,
                                                      onSubmitted: (_) =>
                                                          FocusScope.of(context)
                                                              .requestFocus(
                                                                  _icFocus),
                                                    ),
                                                    const SizedBox(height: 16),
                                                    _label(AppStrings.t(
                                                        'worker.register.ic')),
                                                    const SizedBox(height: 8),
                                                    _field(
                                                      controller: _ic,
                                                      focusNode: _icFocus,
                                                      hint: 'XXXXXX-XX-XXXX',
                                                      keyboardType:
                                                          TextInputType.number,
                                                      textInputAction:
                                                          TextInputAction.done,
                                                    ),
                                                  ])
                                            : Row(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                    Expanded(
                                                        child: Column(
                                                            crossAxisAlignment:
                                                                CrossAxisAlignment
                                                                    .start,
                                                            children: [
                                                          _label(AppStrings.t(
                                                              'worker.register.phone')),
                                                          const SizedBox(
                                                              height: 8),
                                                          _field(
                                                            controller: _phone,
                                                            focusNode:
                                                                _phoneFocus,
                                                            hint:
                                                                '+60 1X-XXX XXXX',
                                                            keyboardType:
                                                                TextInputType
                                                                    .phone,
                                                            textInputAction:
                                                                TextInputAction
                                                                    .next,
                                                            onSubmitted: (_) =>
                                                                FocusScope.of(
                                                                        context)
                                                                    .requestFocus(
                                                                        _icFocus),
                                                          ),
                                                        ])),
                                                    const SizedBox(width: 12),
                                                    Expanded(
                                                        child: Column(
                                                            crossAxisAlignment:
                                                                CrossAxisAlignment
                                                                    .start,
                                                            children: [
                                                          _label(AppStrings.t(
                                                              'worker.register.ic')),
                                                          const SizedBox(
                                                              height: 8),
                                                          _field(
                                                            controller: _ic,
                                                            focusNode: _icFocus,
                                                            hint:
                                                                'XXXXXX-XX-XXXX',
                                                            keyboardType:
                                                                TextInputType
                                                                    .number,
                                                            textInputAction:
                                                                TextInputAction
                                                                    .done,
                                                          ),
                                                        ])),
                                                  ]),
                                        const SizedBox(height: 16),

                                        // ── Trade/Skill ──
                                        _label(AppStrings.t(
                                            'worker.register.trade')),
                                        const SizedBox(height: 8),
                                        _dropdownField(),
                                        const SizedBox(height: 16),

                                        // ── Specialties (multi-select) ──
                                        _label(AppSettings.t('Specialties',
                                            '工种', 'Kepakaran')),
                                        const SizedBox(height: 8),
                                        _specialtyPicker(),
                                        const SizedBox(height: 24),

                                        // ── Submit button ──
                                        SizedBox(
                                          height: 52,
                                          child: ElevatedButton(
                                            onPressed: (ld || _otpSending)
                                                ? null
                                                : _register,
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor: AppColors.green,
                                              foregroundColor: AppColors.onAccent,
                                              disabledBackgroundColor: AppColors
                                                  .green
                                                  .withValues(alpha: 0.5),
                                              shape: RoundedRectangleBorder(
                                                  borderRadius: AppRadius.rMd),
                                              elevation: 0,
                                            ),
                                            child: ld
                                                ? const SizedBox(
                                                    height: 20,
                                                    width: 20,
                                                    child:
                                                        CircularProgressIndicator(
                                                            color: AppColors.onAccent,
                                                            strokeWidth: 2.2))
                                                : Text(
                                                    AppStrings.t(
                                                        'worker.register.submit'),
                                                    style: GoogleFonts.inter(
                                                        fontSize: 15,
                                                        fontWeight:
                                                            FontWeight.w800)),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 16),

                                // ── Back to login ──
                                TextButton(
                                  onPressed: () => Navigator.pushReplacement(
                                      context,
                                      MaterialPageRoute(
                                          builder: (_) => const LoginPage())),
                                  child: RichText(
                                    textAlign: TextAlign.center,
                                    text: TextSpan(
                                      style: GoogleFonts.inter(
                                          fontSize: 14,
                                          color: AppColors.darkTextMuted),
                                      children: [
                                        TextSpan(
                                            text: AppStrings.t(
                                                'worker.register.haveAccount')),
                                        TextSpan(
                                          text:
                                              '← ${AppStrings.t('worker.register.backToLogin')}',
                                          style: TextStyle(
                                              color: AppColors.accent,
                                              fontWeight: FontWeight.w700),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text('CIDB Construction 4.0',
                                    textAlign: TextAlign.center,
                                    style: GoogleFonts.inter(
                                        fontSize: 12,
                                        color: AppColors.darkTextMuted)),
                                const SizedBox(height: 8),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                }),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── Shared dark-themed text field ──
  Widget _field({
    required TextEditingController controller,
    FocusNode? focusNode,
    required String hint,
    TextInputType keyboardType = TextInputType.text,
    TextCapitalization textCapitalization = TextCapitalization.none,
    TextInputAction textInputAction = TextInputAction.next,
    List<TextInputFormatter>? inputFormatters,
    ValueChanged<String>? onSubmitted,
  }) {
    return TextField(
      controller: controller,
      focusNode: focusNode,
      keyboardType: keyboardType,
      textCapitalization: textCapitalization,
      inputFormatters: inputFormatters,
      textInputAction: textInputAction,
      onSubmitted: onSubmitted,
      style: GoogleFonts.inter(fontSize: 14, color: AppColors.onAccent),
      decoration: _inputDecoration(hint),
    );
  }

  // ── Password field with toggle ──
  Widget _pwdField({
    required TextEditingController controller,
    FocusNode? focusNode,
    required String hint,
    required bool obscure,
    required VoidCallback onToggle,
    FocusNode? nextFocus,
  }) {
    return TextField(
      controller: controller,
      focusNode: focusNode,
      obscureText: obscure,
      textInputAction:
          nextFocus != null ? TextInputAction.next : TextInputAction.done,
      onSubmitted: nextFocus != null
          ? (_) => FocusScope.of(context).requestFocus(nextFocus)
          : null,
      style: GoogleFonts.inter(fontSize: 14, color: AppColors.onAccent),
      decoration: _inputDecoration(hint).copyWith(
        suffixIcon: IconButton(
          icon: Icon(
            obscure ? Icons.visibility_off_outlined : Icons.visibility_outlined,
            size: 18,
            color: AppColors.darkTextMuted,
          ),
          tooltip: obscure
              ? AppStrings.t('login.showPassword')
              : AppStrings.t('login.hidePassword'),
          onPressed: onToggle,
        ),
      ),
    );
  }

  // ── Dropdown ──
  Widget _dropdownField() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DropdownButtonFormField<String>(
          initialValue: _selectedSkill,
          isExpanded: true,
          dropdownColor: AppColors.darkSurface,
          decoration: _inputDecoration(AppSettings.t(
            'Select your skill level',
            '请选择技能等级',
            'Pilih tahap kemahiran anda',
          )),
          style: GoogleFonts.inter(
              fontSize: 14,
              color: AppColors.onAccent,
              fontWeight: FontWeight.w600),
          icon: const Icon(Icons.keyboard_arrow_down_rounded,
              color: AppColors.darkTextMuted),
          items: _skillOptions
              .map((l) => DropdownMenuItem(
                    value: l.value,
                    child: Text(l.label,
                        style: GoogleFonts.inter(
                            fontSize: 14, color: AppColors.onAccent)),
                  ))
              .toList(),
          onChanged: (v) => setState(() => _selectedSkill = v),
        ),
        if (_selectedSkill != null) ...[
          const SizedBox(height: 6),
          Text(
            TradeLevels.hint(_selectedSkill!),
            style:
                GoogleFonts.inter(fontSize: 12, color: AppColors.darkTextMuted),
          ),
        ],
      ],
    );
  }

  // ── Specialties picker ──
  Widget _specialtyPicker() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: Specialties.all
              .map((value) => FilterChip(
                    label: Text(Specialties.tr(value)),
                    selected: _specialties.contains(value),
                    onSelected: (selected) =>
                        setState(() => Specialties.toggle(_specialties, value, selected)),
                    backgroundColor: AppColors.darkSurface,
                    selectedColor: AppColors.green.withValues(alpha: 0.22),
                    checkmarkColor: AppColors.green,
                    labelStyle: GoogleFonts.inter(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.onAccent,
                    ),
                    side: const BorderSide(color: AppColors.darkBorder),
                  ))
              .toList(),
        ),
        const SizedBox(height: 6),
        Text(
          AppSettings.t(
            'Optional: pick every trade you can work on, or None.',
            '可选：可多选你能从事的工种，也可选择“无”。',
            'Pilihan: pilih semua kemahiran anda, atau Tiada.',
          ),
          style: GoogleFonts.inter(fontSize: 12, color: AppColors.darkTextMuted),
        ),
      ],
    );
  }

  InputDecoration _inputDecoration(String hint) {
    return InputDecoration(
      hintText: hint,
      hintStyle:
          GoogleFonts.inter(fontSize: 15, color: AppColors.darkTextMuted),
      filled: true,
      fillColor: AppColors.darkBg,
      // Baseline: worker-facing inputs must stay >= 52px tall, so no isDense
      // here — 18px vertical padding around a 15px hint lands at ~54px.
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      border: OutlineInputBorder(
          borderRadius: AppRadius.rMd,
          borderSide: const BorderSide(color: AppColors.darkBorder)),
      enabledBorder: OutlineInputBorder(
          borderRadius: AppRadius.rMd,
          borderSide: const BorderSide(color: AppColors.darkBorder)),
      focusedBorder: OutlineInputBorder(
          borderRadius: AppRadius.rMd,
          borderSide: BorderSide(color: AppColors.green, width: 1.5)),
    );
  }

  Widget _label(String s) => Text(s,
      style: GoogleFonts.inter(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.2,
          color: AppColors.darkTextMuted));
}
