import 'package:flutter/material.dart';

import '../services/api_client.dart';

class AccountCredentials {
  const AccountCredentials(this.base, this.email, this.password, this.name);

  final String base;
  final String email;
  final String password;
  final String? name;
}

/// Regular accounts use the HTTPS service without asking for server settings.
/// Self-hosted installations remain an explicit advanced option.
class AccountDialog extends StatefulWidget {
  const AccountDialog({super.key, this.initialBase = ApiClient.defaultBase});

  final String initialBase;

  @override
  State<AccountDialog> createState() => _AccountDialogState();
}

class _AccountDialogState extends State<AccountDialog> {
  final _form = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _name = TextEditingController();
  late final TextEditingController _base;
  bool _register = false;
  late bool _customServer;
  String? _serverError;

  @override
  void initState() {
    super.initState();
    _base = TextEditingController(text: widget.initialBase);
    _customServer = widget.initialBase != ApiClient.defaultBase;
  }

  @override
  void dispose() {
    for (final field in [_base, _email, _password, _name]) {
      field.dispose();
    }
    super.dispose();
  }

  void _submit() {
    if (!_form.currentState!.validate()) return;
    String base;
    try {
      base = ApiClient.normalizeBase(
        _customServer ? _base.text : ApiClient.defaultBase,
      );
    } on ApiException catch (error) {
      setState(() => _serverError = error.message);
      return;
    }
    Navigator.of(context).pop(
      AccountCredentials(
        base,
        _email.text.trim(),
        _password.text,
        _register ? _name.text.trim() : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(_register ? 'Создать аккаунт' : 'Вход в Олений Music'),
    content: SizedBox(
      width: 400,
      child: SingleChildScrollView(
        child: Form(
          key: _form,
          child: AutofillGroup(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Библиотека, синхронизация и персональная «Моя волна».',
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.email],
                  autocorrect: false,
                  decoration: const InputDecoration(labelText: 'Email'),
                  validator: (value) =>
                      RegExp(
                        r'^[^@\s]+@[^@\s]+\.[^@\s]+$',
                      ).hasMatch(value?.trim() ?? '')
                      ? null
                      : 'Введите корректный email',
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _password,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: _register
                      ? TextInputAction.next
                      : TextInputAction.done,
                  autofillHints: [
                    _register
                        ? AutofillHints.newPassword
                        : AutofillHints.password,
                  ],
                  decoration: const InputDecoration(labelText: 'Пароль'),
                  validator: (value) {
                    if (value == null || value.isEmpty) return 'Введите пароль';
                    if (_register && (value.length < 8 || value.length > 128)) {
                      return 'Пароль: 8–128 символов';
                    }
                    return null;
                  },
                  onFieldSubmitted: (_) {
                    if (!_register) _submit();
                  },
                ),
                if (_register) ...[
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _name,
                    textInputAction: TextInputAction.done,
                    autofillHints: const [AutofillHints.nickname],
                    decoration: const InputDecoration(labelText: 'Имя'),
                    validator: (value) {
                      final name = value?.trim() ?? '';
                      return name.isEmpty || name.length > 60
                          ? 'Имя: 1–60 символов'
                          : null;
                    },
                    onFieldSubmitted: (_) => _submit(),
                  ),
                ],
                const SizedBox(height: 12),
                TextButton(
                  onPressed: () => setState(() {
                    _register = !_register;
                    _form.currentState?.reset();
                  }),
                  child: Text(
                    _register ? 'Уже есть аккаунт' : 'Зарегистрироваться',
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() {
                    _customServer = !_customServer;
                    _serverError = null;
                    if (!_customServer) _base.text = ApiClient.defaultBase;
                  }),
                  child: Text(
                    _customServer
                        ? 'Использовать Олений Music'
                        : 'Другой сервер',
                  ),
                ),
                if (_customServer)
                  TextFormField(
                    controller: _base,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: 'Адрес своего сервера',
                      errorText: _serverError,
                    ),
                    onChanged: (_) {
                      if (_serverError != null) {
                        setState(() => _serverError = null);
                      }
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: _submit,
        child: Text(_register ? 'Создать' : 'Войти'),
      ),
    ],
  );
}
