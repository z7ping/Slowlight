import 'dart:convert';

import 'package:flutter/material.dart';

import '../models/user.dart';
import '../services/auth_service.dart';
import '../services/github_sign_in.dart';
import '../ui/fx.dart';

/// 编辑弹窗只返回是否已保存；身份与资料刷新由账号页统一处理。
/// Android 使用已有 FxSheet；Windows 继续沿用 FxDialog。
bool _accountMobile(BuildContext context) {
  final platform = Theme.of(context).platform;
  return platform == TargetPlatform.android || platform == TargetPlatform.iOS;
}

// The form owns its existing request state; Fx owns the desktop surface.
Widget _accountEditorLayout(
  BuildContext context, {
  required String title,
  required bool busy,
  required List<Widget> fields,
  required List<Widget> actions,
}) {
  final body = Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: fields,
  );
  if (_accountMobile(context)) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        body,
        const SizedBox(height: SlowlightSpacing.xl),
        FxDialogActions(actions: actions),
      ],
    );
  }
  return FxDialog.surface(
    context,
    title: title,
    closeEnabled: !busy,
    child: body,
    footerBuilder: (_) => FxDialogActions(actions: actions),
  );
}

Future<bool> authorizeCliLogin(BuildContext context, User user) async {
  const title = '授权命令行';
  if (_accountMobile(context)) {
    final formKey = GlobalKey<_CliLoginFormState>();
    final done = await FxSheet.show<bool>(
      context: context,
      dismissible: false,
      draggable: false,
      showDragHandle: true,
      showCloseButton: false,
      onDismissRequested: () async => formKey.currentState?._cancel(),
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(title, style: SlowlightTypography.cardTitle(sheetContext)),
              const SizedBox(height: 14),
              _CliLoginForm(key: formKey, user: user),
            ],
          ),
        ),
      ),
    );
    return done == true;
  }
  final done = await FxDialog.raw<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _CliLoginForm(user: user),
  );
  return done == true;
}

class _CliLoginForm extends StatefulWidget {
  const _CliLoginForm({super.key, required this.user});

  final User user;

  @override
  State<_CliLoginForm> createState() => _CliLoginFormState();
}

class _CliLoginFormState extends State<_CliLoginForm> {
  final _code = TextEditingController();
  bool _sending = false;
  String? _inputError;
  String? _requestError;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  void _cancel() {
    if (!_sending) FxDialog.finish<bool>(context, false);
  }

  Future<void> _approve() async {
    if (_sending) return;
    final code = _code.text.trim();
    if (!RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(code)) {
      setState(() => _inputError = '请完整粘贴终端显示的授权码');
      return;
    }
    setState(() {
      _sending = true;
      _inputError = null;
      _requestError = null;
    });
    try {
      await AuthService.approveCliLogin(code, widget.user.id);
      if (mounted) FxDialog.finish<bool>(context, true);
    } catch (error) {
      if (mounted) {
        setState(() => _requestError = error is StateError
            ? error.message.toString()
            : '授权结果未确认，请先查看终端结果再重试');
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) FxDialog.requestDismiss(context, fromBack: true,
        onDismissRequested: () async { await Future<void>.sync(_cancel); });
    },
    child: _accountEditorLayout(
      context,
      title: '授权命令行',
      busy: _sending,
      fields: [
        Text('确认后，终端可访问账号「${widget.user.nickname.isEmpty ? widget.user.username : widget.user.nickname}」的云端数据。请仅使用你自己发起的授权码。'),
        const SizedBox(height: 12),
        FxInput(
          controller: _code,
          label: '授权码',
          errorText: _inputError,
          enabled: !_sending,
          onChanged: (_) {
            if (_inputError != null || _requestError != null) {
              setState(() {
                _inputError = null;
                _requestError = null;
              });
            }
          },
        ),
        if (_requestError != null) ...[
          const SizedBox(height: 8),
          Text(_requestError!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ],
      ],
      actions: [
        FxButton(label: '取消', variant: FxButtonVariant.outline,
          onPressed: _sending ? null : () => FxDialog.requestDismiss(context,
            onDismissRequested: () async { await Future<void>.sync(_cancel); })),
        FxButton(label: _sending ? '授权中…' : '确认授权',
          onPressed: _sending ? null : _approve),
      ],
    ),
  );
}

Future<bool> editCloudNickname(BuildContext context, User user) async {
  if (_accountMobile(context)) {
    final formKey = GlobalKey<_NicknameFormState>();
    final done = await FxSheet.show<bool>(
      context: context,
      dismissible: false,
      draggable: false,
      showDragHandle: true,
      showCloseButton: false,
      onDismissRequested: () async => formKey.currentState?._cancel(),
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('修改昵称', style: SlowlightTypography.cardTitle(sheetContext)),
            const SizedBox(height: 14),
            _NicknameForm(key: formKey, initialName: user.nickname),
          ],
        ),
      ),
    );
    return done == true;
  }
  final done = await FxDialog.raw<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _NicknameForm(initialName: user.nickname),
  );
  return done == true;
}

Future<bool> manageAccountPassword(BuildContext context, {
  required bool alreadySet,
  required String username,
}) async {
  if (_accountMobile(context)) {
    final formKey = GlobalKey<_PasswordFormState>();
    final done = await FxSheet.show<bool>(
      context: context,
      dismissible: false,
      draggable: false,
      showDragHandle: true,
      showCloseButton: false,
      onDismissRequested: () async => formKey.currentState?._cancel(),
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                alreadySet ? '修改登录密码' : '设置账号密码',
                style: SlowlightTypography.cardTitle(sheetContext),
              ),
              const SizedBox(height: 14),
              _PasswordForm(
                key: formKey,
                alreadySet: alreadySet,
                username: username,
              ),
            ],
          ),
        ),
      ),
    );
    return done == true;
  }
  final done = await FxDialog.raw<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _PasswordForm(alreadySet: alreadySet, username: username),
  );
  return done == true;
}

class _NicknameForm extends StatefulWidget {
  const _NicknameForm({super.key, required this.initialName});
  final String initialName;

  @override
  State<_NicknameForm> createState() => _NicknameFormState();
}

class _NicknameFormState extends State<_NicknameForm> {
  late final TextEditingController _name =
      TextEditingController(text: widget.initialName);
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _cancel() async {
    if (_saving) return;
    if (_name.text.trim() != widget.initialName.trim()) {
      final confirmed = await FxDialog.confirm(
        context: context,
        title: '放弃未保存的昵称？',
        content: '本次昵称修改尚未保存，离开后草稿将丢失。',
        cancelText: '继续编辑',
        confirmText: '放弃修改',
        destructive: true,
        draftDiscard: true,
      );
      if (confirmed != true || !mounted) return;
    }
    if (mounted) FxDialog.finish<bool>(context, false);
  }

  Future<void> _save() async {
    if (_saving) return;
    final value = _name.text.trim();
    if (value.isEmpty || value.runes.length > 50) {
      setState(() => _error = '昵称应为 1–50 个字符');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await AuthService.updateNickname(value);
      if (mounted) FxDialog.finish<bool>(context, true);
    } catch (error) {
      FxNotice.recordError('保存昵称失败', error);
      if (mounted) {
        setState(() => _error = FxNotice.readableError(error));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) FxDialog.requestDismiss(context, fromBack: true,
        onDismissRequested: () async { await Future<void>.sync(_cancel); });
    },
    child: _accountEditorLayout(
      context,
      title: '修改昵称',
      busy: _saving,
      fields: [
      FxInput(
        key: const ValueKey('account.nickname.input'),
        controller: _name,
        label: '昵称',
        errorText: _error,
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        maxLength: 50,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) { if (!_saving) _save(); },
        enabled: !_saving,
      ),
      ],
      actions: [
        FxButton(label: '取消', variant: FxButtonVariant.outline,
          onPressed: _saving ? null : () => FxDialog.requestDismiss(context,
            onDismissRequested: () async { await Future<void>.sync(_cancel); })),
        FxButton(key: const ValueKey('account.nickname.save'),
          label: _saving ? '保存中…' : '保存',
          onPressed: _saving ? null : _save),
      ],
    ),
  );
}

class _PasswordForm extends StatefulWidget {
  const _PasswordForm({super.key, required this.alreadySet, required this.username});
  final bool alreadySet;
  final String username;

  @override
  State<_PasswordForm> createState() => _PasswordFormState();
}

class _PasswordFormState extends State<_PasswordForm> {
  final _username = TextEditingController();
  final _old = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _saving = false;
  bool _showPassword = false;
  String? _usernameError;
  String? _oldError;
  String? _passwordError;
  String? _confirmError;
  String? _formError;

  @override
  void dispose() {
    _username.dispose();
    _old.dispose();
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  bool get _hasDraft =>
      _username.text.trim().isNotEmpty ||
      _old.text.isNotEmpty ||
      _password.text.isNotEmpty ||
      _confirm.text.isNotEmpty;

  Future<void> _cancel() async {
    if (_saving) return;
    if (_hasDraft) {
      final confirmed = await FxDialog.confirm(
        context: context,
        title: '放弃未保存的密码修改？',
        content: '离开后尚未提交的账号和密码输入将丢失。',
        cancelText: '继续编辑',
        confirmText: '放弃修改',
        destructive: true,
        draftDiscard: true,
      );
      if (confirmed != true || !mounted) return;
    }
    if (mounted) FxDialog.finish<bool>(context, false);
  }

  Future<void> _save() async {
    if (_saving) return;
    final username = _username.text.trim();
    final password = _password.text;
    final invalidUsername = !widget.alreadySet &&
        (!RegExp(r'^[a-zA-Z][a-zA-Z0-9_]{2,29}$').hasMatch(username) ||
         username.toLowerCase().startsWith('github_'));
    final invalidPassword =
        utf8.encode(password).length < 10 || utf8.encode(password).length > 72;
    final invalidConfirm = !invalidPassword && password != _confirm.text;
    final missingOld = widget.alreadySet && _old.text.isEmpty;
    setState(() {
      _usernameError = invalidUsername
          ? '账号须为 3–30 位字母、数字或下划线，以字母开头且不能使用 github_ 前缀'
          : null;
      _passwordError = invalidPassword ? '密码须为 10–72 字节' : null;
      _confirmError = invalidConfirm ? '两次输入的密码不一致' : null;
      _oldError = missingOld ? '请填写当前密码' : null;
      _formError = null;
    });
    if (invalidUsername || invalidPassword || invalidConfirm || missingOld) {
      return;
    }

    setState(() => _saving = true);
    try {
      if (widget.alreadySet) {
        await AuthService.changePassword(
          currentPassword: _old.text,
          newPassword: password,
        );
      } else {
        // 再次核对 GitHub 身份；不能只凭一个旧的已登录 JWT 认领密码。
        final verified = await GitHubSignIn.signIn(
          linkExisting: true,
          shouldContinue: () => mounted && _saving,
        );
        if (!verified || !mounted) return;
        await AuthService.setupPassword(username: username, password: password);
      }
      if (mounted) FxDialog.finish<bool>(context, true);
    } catch (error) {
      FxNotice.recordError('账号密码操作失败', error);
      if (mounted) {
        final message = FxNotice.readableError(error);
        setState(() {
          if (message.contains('登录账号已被使用')) {
            _usernameError = '该登录账号已被使用，请更换';
          } else if (message.contains('原密码不正确')) {
            _oldError = message;
          } else {
            _formError = message;
          }
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) FxDialog.requestDismiss(context, fromBack: true,
        onDismissRequested: () async { await Future<void>.sync(_cancel); });
    },
    child: _accountEditorLayout(
      context,
      title: widget.alreadySet ? '修改登录密码' : '设置账号密码',
      busy: _saving,
      fields: [
      if (!widget.alreadySet) ...[
        const Text('设置后可以使用 GitHub 或账号密码登录同一个 Slowlight 账号。保存前需要重新验证 GitHub 身份。'),
        const SizedBox(height: 12),
        FxInput(
          key: const ValueKey('account.password.username'),
          label: '登录账号',
          placeholder: '3–30 位字母、数字、下划线',
          controller: _username,
          errorText: _usernameError,
          onChanged: (_) {
            if (_usernameError != null || _formError != null) {
              setState(() {
                _usernameError = null;
                _formError = null;
              });
            }
          },
          enabled: !_saving,
        ),
      ] else ...[
        Text('登录账号：${widget.username}'),
        const SizedBox(height: 12),
        FxInput(
          label: '当前密码',
          controller: _old,
          errorText: _oldError,
          onChanged: (_) {
            if (_oldError != null || _formError != null) {
              setState(() {
                _oldError = null;
                _formError = null;
              });
            }
          },
          obscureText: !_showPassword,
          enabled: !_saving,
        ),
      ],
      const SizedBox(height: 12),
      FxInput(
        key: const ValueKey('account.password.new'),
        label: widget.alreadySet ? '新密码' : '登录密码',
        controller: _password,
        errorText: _passwordError,
        onChanged: (_) {
          if (_passwordError != null || _confirmError != null ||
              _formError != null) {
            setState(() {
              _passwordError = null;
              _confirmError = null;
              _formError = null;
            });
          }
        },
        obscureText: !_showPassword,
        enabled: !_saving,
      ),
      const SizedBox(height: 12),
      FxInput(
        label: '确认密码',
        controller: _confirm,
        errorText: _confirmError,
        onChanged: (_) {
          if (_confirmError != null || _formError != null) {
            setState(() {
              _confirmError = null;
              _formError = null;
            });
          }
        },
        obscureText: !_showPassword,
        enabled: !_saving,
      ),
      Align(
        alignment: Alignment.centerRight,
        child: FxButton(
          label: _showPassword ? '隐藏密码' : '显示密码',
          size: FxButtonSize.sm,
          variant: FxButtonVariant.ghost,
          onPressed: _saving ? null : () {
            setState(() => _showPassword = !_showPassword);
          },
        ),
      ),
      if (_formError != null) ...[
        const SizedBox(height: SlowlightSpacing.md),
        Text(
          _formError!,
          key: const ValueKey('account.password.form_error'),
          style: SlowlightTypography.secondary(context)
              .copyWith(color: Theme.of(context).colorScheme.error),
        ),
      ],
      ],
      actions: [
        FxButton(label: '取消', variant: FxButtonVariant.outline,
          onPressed: _saving ? null : () => FxDialog.requestDismiss(context,
            onDismissRequested: () async { await Future<void>.sync(_cancel); })),
        FxButton(key: const ValueKey('account.password.save'),
          label: _saving ? '处理中…' : widget.alreadySet ? '修改密码' : '验证并设置',
          onPressed: _saving ? null : _save),
      ],
    ),
  );
}
