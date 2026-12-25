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
  final _email = TextEditingController();
  final _otp = TextEditingController();
  final _pwd = TextEditingController();
  final _pwd2 = TextEditingController();
  final _phone = TextEditingController();
  final _ic = TextEditingController();

  // FocusNodes for keyboard "next" action chaining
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

  /// Gate for the Register button: a code must have been requested, the form
  /// email must still match the address it was sent to, and the code must be
  /// exactly 6 digits. [_register] repeats the same check so the existing
  /// toast stays the single source of the error message.
  bool get _otpComplete {
    if (!_otpRequested || _otpEmail == null) return false;
    if (_otpEmail != _email.text.trim().toLowerCase()) return false;
    return _otp.text.length == 6;
  }

  // Keep the Register button in sync while the email / code is being typed.
  void _onOtpGateChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _email.addListener(_onOtpGateChanged);
    _otp.addListener(_onOtpGateChanged);
    _anim.forward();
  }

  @override
  void dispose() {
    _email.removeListener(_onOtpGateChanged);
    _otp.removeListener(_onOtpGateChanged);
    _name.dispose();
    _email.dispose();
    _otp.dispose();
    _pwd.dispose();
    _pwd2.dispose();
    _phone.dispose();
    _ic.dispose();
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
      toast(AppSettings.t('Please enter your IC number', '请输入身份证号码',
          'Sila masukkan nombor IC anda'));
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
      value: SystemUiOverlayStyle.dark,
      child: Scaffold(
        backgroundColor: AppColors.bgMain,
        body: Container(
          decoration: BoxDecoration(color: AppColors.bgMain),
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
                                        color: AppColors.navy)),
                                const SizedBox(height: 4),
                                Text(AppStrings.t('worker.register.subtitle'),
                                    textAlign: TextAlign.center,
                                    style: GoogleFonts.inter(
                                        fontSize: 13,
                                        color: AppColors.textMuted)),
                                const SizedBox(height: 24),

                                // ── Card ──
                                Container(
                                  padding: EdgeInsets.all(cardPad),
                                  decoration: BoxDecoration(
                                    color: AppColors.bgCard,
                                    borderRadius: AppRadius.rMd,
                                    border: Border.all(color: AppColors.border),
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

                                        // ── Specialties (multi-select
                                        // combobox) ──
                                        _label(AppSettings.t(
                                            'Specialties', '工种', 'Kepakaran')),
                                        const SizedBox(height: 8),
                                        _specialtyPicker(),
                                        const SizedBox(height: 24),

                                        // ── Submit button ──
                                        SizedBox(
                                          height: 52,
                                          child: ElevatedButton(
                                            // Disabled until the email OTP is
                                            // exactly 6 digits for the email
                                            // currently in the form.
                                            onPressed: (ld ||
                                                    _otpSending ||
                                                    !_otpComplete)
                                                ? null
                                                : _register,
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor: AppColors.green,
                                              foregroundColor:
                                                  AppColors.onAccent,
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
                                                            color: AppColors
                                                                .onAccent,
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
                                          color: AppColors.textMuted),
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
                                        color: AppColors.textMuted)),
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
      style: GoogleFonts.inter(fontSize: 14, color: AppColors.textPrimary),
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
      style: GoogleFonts.inter(fontSize: 14, color: AppColors.textPrimary),
      decoration: _inputDecoration(hint).copyWith(
        suffixIcon: IconButton(
          icon: Icon(
            obscure ? Icons.visibility_off_outlined : Icons.visibility_outlined,
            size: 18,
            color: AppColors.textMuted,
          ),
          tooltip: obscure
              ? AppStrings.t('login.showPassword')
              : AppStrings.t('login.hidePassword'),
          onPressed: onToggle,
        ),
      ),
    );
  }

  // ── Trade/Skill combobox ──
  //
  // Material 3 `DropdownMenu` renders the closed state as a normal input field
  // with a chevron and opens a single-select menu on tap, so the four levels no
  // longer occupy four permanent rows. `requestFocusOnTap: false` keeps the
  // field read-only (a select, not a free-text search box) so the mobile
  // keyboard never covers the menu.
  Widget _dropdownField() {
    TradeLevel? selected;
    for (final level in _skillOptions) {
      if (level.value == _selectedSkill) {
        selected = level;
        break;
      }
    }
    final hint = AppSettings.t(
      'Select your skill level',
      '请选择技能等级',
      'Pilih tahap kemahiran anda',
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DropdownMenu<TradeLevel>(
          initialSelection: selected,
          requestFocusOnTap: false,
          expandedInsets: EdgeInsets.zero,
          menuHeight: 260,
          hintText: hint,
          textStyle: GoogleFonts.inter(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary,
          ),
          inputDecorationTheme: _inputDecorationTheme(hint),
          onSelected: (level) {
            if (level == null) return;
            setState(() => _selectedSkill = level.value);
          },
          dropdownMenuEntries: [
            for (final level in _skillOptions)
              DropdownMenuEntry<TradeLevel>(
                value: level,
                label: level.label,
              ),
          ],
        ),
        if (selected != null) ...[
          const SizedBox(height: 6),
          Text(
            TradeLevels.hint(selected.value),
            style: GoogleFonts.inter(fontSize: 12, color: AppColors.textMuted),
          ),
        ],
      ],
    );
  }

  // ── Specialties multi-select combobox ──
  //
  // Same collapsed shape as the Trade/Skill combobox above: one input-height
  // field that shows the current selection plus a chevron and opens a menu on
  // tap, instead of eleven permanent FilterChip rows. `closeOnActivate: false`
  // keeps the menu open after each tap because specialties stay multi-select,
  // and `Specialties.toggle` still enforces the "None is exclusive" rule.
  Widget _specialtyPicker() {
    final hint = AppSettings.t(
      'Select your specialties',
      '请选择工种',
      'Pilih kepakaran anda',
    );
    final selectedLabels = Specialties.all
        .where(_specialties.contains)
        .map(Specialties.tr)
        .toList();
    final hasSelection = selectedLabels.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LayoutBuilder(builder: (context, constraints) {
          return MenuAnchor(
            style: MenuStyle(
              backgroundColor: WidgetStatePropertyAll(AppColors.bgCard),
              // Match the field width so the dropdown reads as its own popup.
              minimumSize:
                  WidgetStatePropertyAll(Size(constraints.maxWidth, 0)),
              padding: const WidgetStatePropertyAll(
                  EdgeInsets.symmetric(vertical: 6)),
              shape: WidgetStatePropertyAll(RoundedRectangleBorder(
                borderRadius: AppRadius.rMd,
                side: BorderSide(color: AppColors.border),
              )),
            ),
            // Eleven options would overflow a short phone screen, so cap the
            // menu and let it scroll instead of pushing entries off-screen.
            menuChildren: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: SingleChildScrollView(
                  // The page itself already owns the primary scroll
                  // controller; attaching a second one here trips Flutter's
                  // "PrimaryScrollController is attached to more than one
                  // ScrollPosition" assertion in debug builds.
                  primary: false,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final value in Specialties.all)
                        _specialtyOption(value),
                    ],
                  ),
                ),
              ),
            ],
            builder: (context, controller, child) {
              final open = controller.isOpen;
              return InkWell(
                borderRadius: AppRadius.rMd,
                onTap: () => open ? controller.close() : controller.open(),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 54),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
                  decoration: BoxDecoration(
                    color: AppColors.bgMain,
                    borderRadius: AppRadius.rMd,
                    border: Border.all(
                      color: open ? AppColors.green : AppColors.border,
                      width: open ? 1.5 : 1,
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          hasSelection ? selectedLabels.join(', ') : hint,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.inter(
                            fontSize: 14,
                            fontWeight: hasSelection
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color: hasSelection
                                ? AppColors.textPrimary
                                : AppColors.textMuted,
                          ),
                        ),
                      ),
                      Icon(
                        open ? Icons.expand_less : Icons.expand_more,
                        size: 20,
                        color: AppColors.textMuted,
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        }),
        const SizedBox(height: 6),
        Text(
          AppSettings.t(
            'Optional: pick every trade you can work on, or None.',
            '可选：可多选你能从事的工种，也可选择“无”。',
            'Pilihan: pilih semua kemahiran anda, atau Tiada.',
          ),
          style: GoogleFonts.inter(fontSize: 12, color: AppColors.textMuted),
        ),
      ],
    );
  }

  // One row of the specialties combobox: checkbox + label. The checkbox is
  // display-only (IgnorePointer) so the tap always lands on the MenuItemButton
  // and toggles exactly once.
  Widget _specialtyOption(String value) {
    final selected = _specialties.contains(value);
    return MenuItemButton(
      closeOnActivate: false,
      onPressed: () =>
          setState(() => Specialties.toggle(_specialties, value, !selected)),
      leadingIcon: IgnorePointer(
        child: Checkbox(
          value: selected,
          onChanged: (_) {},
          activeColor: AppColors.green,
          checkColor: AppColors.onAccent,
          side: BorderSide(color: AppColors.border),
          visualDensity: VisualDensity.compact,
        ),
      ),
      child: Text(
        Specialties.tr(value),
        style: GoogleFonts.inter(
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
          color: AppColors.textPrimary,
        ),
      ),
    );
  }

  InputDecoration _inputDecoration(String hint) {
    return InputDecoration(
      hintText: hint,
      hintStyle: GoogleFonts.inter(fontSize: 14, color: AppColors.textMuted),
      filled: true,
      fillColor: AppColors.bgMain,
      // Baseline: worker-facing inputs must stay >= 52px tall, so no isDense
      // here — 18px vertical padding around a 15px hint lands at ~54px.
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      border: OutlineInputBorder(
          borderRadius: AppRadius.rMd,
          borderSide: BorderSide(color: AppColors.border)),
      enabledBorder: OutlineInputBorder(
          borderRadius: AppRadius.rMd,
          borderSide: BorderSide(color: AppColors.border)),
      focusedBorder: OutlineInputBorder(
          borderRadius: AppRadius.rMd,
          borderSide: BorderSide(color: AppColors.green, width: 1.5)),
    );
  }

  // DropdownMenu takes a theme rather than a decoration, so mirror the shared
  // input decoration so the combobox matches the text fields exactly.
  InputDecorationTheme _inputDecorationTheme(String hint) {
    final d = _inputDecoration(hint);
    return InputDecorationTheme(
      filled: d.filled,
      fillColor: d.fillColor,
      contentPadding: d.contentPadding,
      border: d.border,
      enabledBorder: d.enabledBorder,
      focusedBorder: d.focusedBorder,
      hintStyle: d.hintStyle,
    );
  }

  Widget _label(String s) => Text(s,
      style: GoogleFonts.inter(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.2,
          color: AppColors.textMuted));
}
