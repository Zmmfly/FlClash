import 'dart:convert';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/models/profile.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum _ChainField { entry, address, authentication }

typedef _Socks5Endpoint = ({Uri address, String username, String password});

final _whitespace = RegExp(r'\s');

_Socks5Endpoint? _parseEndpoint(String text) {
  final value = text.trim();
  if (_whitespace.hasMatch(value)) return null;
  final uri = Uri.tryParse(value.contains('://') ? value : 'socks5://$value');
  if (uri == null ||
      !const {'socks', 'socks5', 'socks5h'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.host.contains('%') ||
      !uri.hasPort ||
      uri.port < 1 ||
      uri.port > 65535 ||
      (uri.path.isNotEmpty && uri.path != '/') ||
      uri.hasQuery) {
    return null;
  }
  final userInfo = uri.userInfo;
  final colon = userInfo.indexOf(':');
  try {
    return (
      address: Uri(scheme: 'socks5', host: uri.host, port: uri.port),
      username: Uri.decodeComponent(
        colon < 0 ? userInfo : userInfo.substring(0, colon),
      ),
      password: colon < 0
          ? ''
          : Uri.decodeComponent(userInfo.substring(colon + 1)),
    );
  } on FormatException {
    return null;
  }
}

class Socks5ChainForm extends ConsumerStatefulWidget {
  const Socks5ChainForm({super.key});

  @override
  ConsumerState<Socks5ChainForm> createState() => _Socks5ChainFormState();
}

class _Socks5ChainFormState extends ConsumerState<Socks5ChainForm> {
  final _address = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  int? _entryId;
  bool _attempted = false;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final entries = _entries(ref.read(profilesProvider));
    _entryId =
        entries.getProfile(ref.read(currentProfileIdProvider))?.id ??
        entries.singleOrNull?.id;
  }

  @override
  void dispose() {
    _address.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  List<Profile> _entries(List<Profile> profiles) => [
    for (final profile in profiles)
      if (profile.type != ProfileType.custom) profile,
  ];

  void _onInputChanged(String _) {
    if (_attempted || _error != null) setState(() => _error = null);
  }

  void _fillEndpoint(_Socks5Endpoint endpoint) {
    final hostPort = endpoint.address.authority;
    _address.value = TextEditingValue(
      text: hostPort,
      selection: TextSelection.collapsed(offset: hostPort.length),
    );
    _username.text = endpoint.username;
    _password.text = endpoint.password;
  }

  void _onAddressChanged(String value) {
    if (_parseEndpoint(value) case final endpoint?
        when endpoint.username.isNotEmpty || endpoint.password.isNotEmpty) {
      _fillEndpoint(endpoint);
    }
    _onInputChanged(value);
  }

  Future<void> _pasteEndpoint() async {
    final data = await Clipboard.getData(
      Clipboard.kTextPlain,
    ).onError<Exception>((_, _) => null);
    if (!mounted || _saving) return;
    final text = data?.text ?? '';
    final endpoint = _parseEndpoint(text);
    if (endpoint == null) {
      final message = context.appLocalizations.socks5ChainInvalidAddress;
      setState(() => _error = message);
      return;
    }
    _fillEndpoint(endpoint);
    _onInputChanged(text);
  }

  Future<void> _pickEntry(List<Profile> entries) async {
    final l = context.appLocalizations;
    final entry = entries.getProfile(_entryId);
    final selected = await showNestedSheet<Profile>(
      context,
      builder: (context) => SelectionSheet<Profile>(
        title: l.socks5ChainEntry,
        sections: [SelectionSection(items: entries)],
        labelBuilder: (profile) => profile.realLabel,
        selectedOf: (_) => entry,
        onSelected: (profile) => Navigator.of(context).pop(profile),
      ),
    );
    if (selected == null || !mounted) return;
    setState(() {
      _entryId = selected.id;
      _error = null;
    });
  }

  ({_ChainField field, String message})? _issue(Profile? entry, Uri? address) {
    final l = context.appLocalizations;
    if (entry == null) {
      return (field: _ChainField.entry, message: l.socks5ChainInvalidEntry);
    }
    if (address == null) {
      return (field: _ChainField.address, message: l.socks5ChainInvalidAddress);
    }
    final username = _username.text;
    final password = _password.text;
    if (username.isEmpty != password.isEmpty ||
        utf8.encode(username).length > 255 ||
        utf8.encode(password).length > 255) {
      return (
        field: _ChainField.authentication,
        message: l.socks5ChainInvalidAuth,
      );
    }
    return null;
  }

  Future<void> _save(Profile? entry) async {
    if (_saving) return;
    final address = _parseEndpoint(_address.text)?.address;
    if (_issue(entry, address) != null) {
      setState(() => _attempted = true);
      return;
    }
    final l = context.appLocalizations;
    FocusScope.of(context).unfocus();
    setState(() {
      _attempted = true;
      _saving = true;
      _error = null;
    });
    try {
      await ref
          .read(profilesActionProvider.notifier)
          .addSocks5Chain(
            entryProfileId: entry!.id,
            exit: address!,
            username: _username.text,
            password: _password.text,
          );
      if (mounted) Navigator.of(context).pop();
    } on MessageException catch (error) {
      _error = error.message;
    } catch (_) {
      _error = l.databaseWriteFailedTip;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.appLocalizations;
    final entries = _entries(ref.watch(profilesProvider));
    final entry = entries.getProfile(_entryId);
    final issue = _attempted
        ? _issue(entry, _parseEndpoint(_address.text)?.address)
        : null;
    return PopGuard(
      onPop: _saving ? (_) => false : null,
      child: FormPage(
        title: l.socks5Chain,
        saveLabel: l.create,
        saving: _saving,
        onSave: () => _save(entry),
        error: entries.isEmpty
            ? l.socks5ChainNoProfiles
            : _error ?? issue?.message,
        children: [
          generateSection(
            items: [
              FormRow(
                title: l.socks5ChainEntry,
                invalid: issue?.field == _ChainField.entry,
                onPressed: entries.isEmpty || _saving
                    ? null
                    : () => _pickEntry(entries),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 4,
                  children: [
                    Flexible(child: Text(entry?.realLabel ?? l.select)),
                    const GlyphIcon(AppGlyphs.chevronForward),
                  ],
                ),
              ),
              FormRow(
                title: l.socks5ChainAddress,
                invalid: issue?.field == _ChainField.address,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: FormRowTextField(
                        controller: _address,
                        hintText: 'host:port',
                        keyboardType: TextInputType.url,
                        autocorrect: false,
                        inputFormatters: TextInputLimits.limit(
                          TextInputLimits.url,
                        ),
                        onChanged: _onAddressChanged,
                      ),
                    ),
                    MinIconButtonTheme(
                      child: IconButton(
                        tooltip: l.paste,
                        icon: const GlyphIcon(AppGlyphs.paste),
                        onPressed: _saving ? null : _pasteEndpoint,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          generateSection(
            title: l.authentication,
            items: [
              FormRow(
                title: l.username,
                invalid: issue?.field == _ChainField.authentication,
                trailing: FormRowTextField(
                  controller: _username,
                  autocorrect: false,
                  onChanged: _onInputChanged,
                ),
              ),
              FormRow(
                title: l.password,
                invalid: issue?.field == _ChainField.authentication,
                trailing: FormRowSecretTextField(
                  controller: _password,
                  onChanged: _onInputChanged,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
