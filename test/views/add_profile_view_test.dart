import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/providers/database.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/profiles/add.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart';

import '../helpers/host_scaffold.dart';
import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

class _RecordingProfilesAction extends ProfilesAction {
  final batches = <List<String>>[];
  final singles = <String>[];
  final ageSecretKeys = <String>[];
  final chains =
      <({int entryProfileId, Uri exit, String username, String password})>[];
  MessageException? chainError;

  @override
  Future<void> addProfileFromLink(
    String link, {
    String? label,
    String ageSecretKey = '',
  }) async {
    singles.add(link);
    ageSecretKeys.add(ageSecretKey);
  }

  @override
  Future<void> addProfilesFromLinks(List<String> links) async =>
      batches.add(links);

  @override
  Future<void> addSocks5Chain({
    required int entryProfileId,
    required Uri exit,
    required String username,
    required String password,
  }) async {
    chains.add((
      entryProfileId: entryProfileId,
      exit: exit,
      username: username,
      password: password,
    ));
    if (chainError case final error?) throw error;
  }
}

Finder _field(String title) => find.descendant(
  of: find.widgetWithText(FormRow, title),
  matching: find.byType(TextFormField),
);

void _mockClipboard(WidgetTester tester, String? Function() read) {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method != 'Clipboard.getData') return null;
    final text = read();
    return text == null ? null : {'text': text};
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
}

ProviderContainer _containerFor(
  WidgetTester tester, {
  ProfilesAction? profilesAction,
  List<Profile> profiles = const [],
  Size size = const Size(1400, 1000),
}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final container = ProviderContainer(
    overrides: [
      profilesProvider.overrideWith(() => TestProfiles(profiles)),
      if (profilesAction != null)
        profilesActionProvider.overrideWith(() => profilesAction),
    ],
  );
  addTearDown(container.dispose);
  globalState.container = container;
  container.read(viewSizeProvider.notifier).update((_) => size);
  return container;
}

Future<void> _openMenu(WidgetTester tester, ProviderContainer container) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: TestApp(
        child: HostScaffold(
          body: Center(
            child: AddProfileMenu(
              builder: (open) =>
                  FilledButton(onPressed: open, child: const Text('add')),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('add'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('offers import, custom, and SOCKS5 chain entries', (
    tester,
  ) async {
    final container = _containerFor(tester);

    await _openMenu(tester, container);

    final l10n = currentAppLocalizations;
    expect(find.text(l10n.qrcode), findsOne);
    expect(find.text(l10n.file), findsOne);
    expect(find.text(l10n.link), findsOne);
    expect(find.text(l10n.customProfile), findsOne);
    expect(find.text(l10n.socks5Chain), findsOne);
    expect(tester.takeException(), null);
  });

  testWidgets('the entry row clears the form header on mobile', (tester) async {
    final container = _containerFor(
      tester,
      size: const Size(390, 844),
      profiles: [Profile.normal(label: 'Entry')],
    );
    await _openMenu(tester, container);
    final l10n = currentAppLocalizations;
    await tester.tap(find.text(l10n.socks5Chain));
    await tester.pumpAndSettle();

    final header = find.descendant(
      of: find.byType(FormPage),
      matching: find.byType(ScaffoldBar),
    );
    final entry = find.widgetWithText(FormRow, l10n.socks5ChainEntry);
    expect(
      tester.getTopLeft(entry).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(header).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('creates a chain from a chosen profile and a pasted SOCKS link', (
    tester,
  ) async {
    final action = _RecordingProfilesAction();
    final subscription = Profile.normal(
      label: 'Subscription',
      url: 'https://example.com/sub',
    );
    final local = Profile.normal(label: 'Local proxy');
    final container = _containerFor(
      tester,
      profilesAction: action,
      profiles: [
        subscription,
        local,
        Profile.custom(label: 'Custom configuration'),
      ],
    );
    await _openMenu(tester, container);

    final l10n = currentAppLocalizations;
    await tester.tap(find.text(l10n.socks5Chain));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FormRow, l10n.socks5ChainEntry));
    await tester.pumpAndSettle();
    expect(find.text('Custom configuration'), findsNothing);
    await tester.tap(find.text(local.label));
    await tester.pumpAndSettle();

    _mockClipboard(
      tester,
      () => 'socks5://alice:p%40ss@[2001:db8::1]:1080#Office',
    );
    final address = _field(l10n.socks5ChainAddress);
    await tester.showKeyboard(address);
    final editable = find.descendant(
      of: address,
      matching: find.byType(EditableText),
    );
    await tester
        .state<EditableTextState>(editable)
        .pasteText(SelectionChangedCause.toolbar);
    await tester.pump();
    expect(find.text('[2001:db8::1]:1080'), findsOne);
    expect(find.text('alice'), findsOne);
    expect(
      tester
          .widget<EditableText>(
            find.descendant(
              of: _field(l10n.password),
              matching: find.byType(EditableText),
            ),
          )
          .obscureText,
      isTrue,
    );
    await tester.tap(find.text(l10n.create));
    await tester.pumpAndSettle();

    expect(action.chains, [
      (
        entryProfileId: local.id,
        exit: Uri.parse('socks5://[2001:db8::1]:1080'),
        username: 'alice',
        password: 'p@ss',
      ),
    ]);
    expect(find.text(l10n.socks5Chain), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the paste button replaces the endpoint from a SOCKS5h link', (
    tester,
  ) async {
    final action = _RecordingProfilesAction();
    final entry = Profile.normal(label: 'Entry');
    final container = _containerFor(
      tester,
      size: const Size(390, 844),
      profilesAction: action,
      profiles: [entry],
    );
    await _openMenu(tester, container);
    final l10n = currentAppLocalizations;
    await tester.tap(find.text(l10n.socks5Chain));
    await tester.pumpAndSettle();
    await tester.enterText(
      _field(l10n.socks5ChainAddress),
      'old.example.com:1080',
    );

    var clipboard = 'https://example.com:1080';
    var clipboardUnavailable = true;
    _mockClipboard(tester, () {
      if (clipboardUnavailable) throw PlatformException(code: 'unavailable');
      return clipboard;
    });
    final paste = find.byTooltip(l10n.paste);
    await tester.tap(paste);
    await tester.pumpAndSettle();
    expect(find.text(l10n.socks5ChainInvalidAddress), findsOne);

    clipboardUnavailable = false;
    await tester.tap(paste);
    await tester.pumpAndSettle();
    expect(find.text(l10n.socks5ChainInvalidAddress), findsOne);
    expect(find.text('old.example.com:1080'), findsOne);

    clipboard = ' socks5h://alice:p%3Ass@exit.example.com:2080\n';
    await tester.tap(paste);
    await tester.pumpAndSettle();
    expect(find.text(l10n.socks5ChainInvalidAddress), findsNothing);
    expect(find.text('exit.example.com:2080'), findsOne);
    expect(find.text('alice'), findsOne);
    await tester.tap(find.byTooltip(l10n.create));
    await tester.pumpAndSettle();

    expect(action.chains, [
      (
        entryProfileId: entry.id,
        exit: Uri.parse('socks5://exit.example.com:2080'),
        username: 'alice',
        password: 'p:ss',
      ),
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('keeps the form open after invalid input or a failed save', (
    tester,
  ) async {
    final action = _RecordingProfilesAction();
    const entry = Profile(
      id: 1,
      label: 'Entry',
      autoUpdateDuration: Duration.zero,
    );
    final container = _containerFor(
      tester,
      profilesAction: action,
      profiles: [entry],
    );
    await _openMenu(tester, container);
    final l10n = currentAppLocalizations;
    await tester.tap(find.text(l10n.socks5Chain));
    await tester.pumpAndSettle();

    await tester.enterText(
      _field(l10n.socks5ChainAddress),
      'example.com:65536',
    );
    await tester.tap(find.text(l10n.create));
    await tester.pumpAndSettle();
    expect(find.text(l10n.socks5ChainInvalidAddress), findsOne);
    expect(action.chains, isEmpty);

    await tester.enterText(_field(l10n.socks5ChainAddress), 'example.com:1080');
    await tester.enterText(_field(l10n.username), 'alice');
    await tester.tap(find.text(l10n.create));
    await tester.pumpAndSettle();
    expect(find.text(l10n.socks5ChainInvalidAuth), findsOne);
    expect(action.chains, isEmpty);

    await tester.enterText(_field(l10n.username), '');
    action.chainError = MessageException(l10n.socks5ChainInvalidEntry);
    await tester.tap(find.text(l10n.create));
    await tester.pumpAndSettle();
    expect(find.text(l10n.socks5ChainInvalidEntry), findsOne);
    expect(action.chains.single.entryProfileId, entry.id);

    action.chainError = null;
    await tester.tap(find.text(l10n.create));
    await tester.pumpAndSettle();
    expect(action.chains, hasLength(2));
    expect(find.text(l10n.socks5Chain), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a chain form with no entry profiles can be cancelled', (
    tester,
  ) async {
    final action = _RecordingProfilesAction();
    final container = _containerFor(
      tester,
      profilesAction: action,
      profiles: [Profile.custom(label: 'Custom configuration')],
    );
    await _openMenu(tester, container);
    final l10n = currentAppLocalizations;
    await tester.tap(find.text(l10n.socks5Chain));
    await tester.pumpAndSettle();
    expect(find.text(l10n.socks5ChainNoProfiles), findsOne);
    await tester.tap(find.text(l10n.cancel));
    await tester.pumpAndSettle();

    expect(action.chains, isEmpty);
    expect(find.text(l10n.socks5Chain), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a batch link import skips existing profiles and adds the rest', (
    tester,
  ) async {
    final action = _RecordingProfilesAction();
    final container = _containerFor(
      tester,
      profilesAction: action,
      profiles: [Profile.normal(url: 'https://example.com/old')],
    );

    await _openMenu(tester, container);

    final l10n = currentAppLocalizations;
    await tester.tap(find.text(l10n.link));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(l10n.batchImport));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField),
      'https://example.com/a\nhttps://example.com/old\nhttps://example.com/b',
    );
    await tester.pump();
    await tester.tap(find.text(l10n.submit));
    await tester.pumpAndSettle();

    expect(action.batches, [
      ['https://example.com/a', 'https://example.com/b'],
    ]);
    expect(tester.takeException(), null);
  });

  testWidgets('the link import takes a proxy share link', (tester) async {
    final action = _RecordingProfilesAction();
    final container = _containerFor(tester, profilesAction: action);

    await _openMenu(tester, container);

    final l10n = currentAppLocalizations;
    await tester.tap(find.text(l10n.link));
    await tester.pumpAndSettle();
    await tester.enterText(
      _field(l10n.link),
      'trojan://pass@example.com:443#HK',
    );
    await tester.pump();
    await tester.tap(find.text(l10n.submit));
    await tester.pumpAndSettle();

    expect(action.singles, ['trojan://pass@example.com:443#HK']);
    expect(tester.takeException(), null);
  });

  testWidgets('the link import passes the age secret key along', (
    tester,
  ) async {
    final action = _RecordingProfilesAction();
    final container = _containerFor(tester, profilesAction: action);

    await _openMenu(tester, container);

    final l10n = currentAppLocalizations;
    await tester.tap(find.text(l10n.link));
    await tester.pumpAndSettle();
    await tester.enterText(_field(l10n.link), 'https://example.com/sub');
    await tester.enterText(_field(l10n.ageSecretKey), ' AGE-SECRET-KEY-1A ');
    await tester.pump();
    await tester.tap(find.text(l10n.submit));
    await tester.pumpAndSettle();

    expect(action.singles, ['https://example.com/sub']);
    expect(action.ageSecretKeys, ['AGE-SECRET-KEY-1A']);
    expect(tester.takeException(), null);
  });

  testWidgets('the link import rejects what is neither kind of link', (
    tester,
  ) async {
    final action = _RecordingProfilesAction();
    final container = _containerFor(tester, profilesAction: action);

    await _openMenu(tester, container);

    final l10n = currentAppLocalizations;
    await tester.tap(find.text(l10n.link));
    await tester.pumpAndSettle();
    await tester.enterText(
      _field(l10n.link),
      'wireguard://key@example.com:51820',
    );
    await tester.pump();
    await tester.tap(find.text(l10n.submit));
    await tester.pumpAndSettle();

    expect(find.text(l10n.invalidLinkTip), findsOne);
    expect(action.singles, isEmpty);
    expect(tester.takeException(), null);
  });
}
