import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/interface.dart';
import 'package:fl_clash/database/database.dart' as db;
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:yaml/yaml.dart';

import '../helpers/app_paths.dart';

class _MockCore extends Mock implements CoreHandlerInterface {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const source = Profile(
    id: 1,
    type: ProfileType.url,
    label: 'Subscription',
    url: 'https://example.com/subscription',
    autoUpdateDuration: Duration.zero,
  );
  late db.Database store;
  late Directory home;
  late _MockCore core;
  late ProviderContainer container;

  setUp(() async {
    loadAppLocalizations(const Locale('en'));
    home = await Directory.systemTemp.createTemp('flclash-socks5-chain-');
    addTearDown(() => home.delete(recursive: true));
    await useAppPaths(home);
    store = db.Database(NativeDatabase.memory());
    addTearDown(store.close);
    db.database = store;
    await store.profilesDao.putAll([source.toCompanion()]);
    core = _MockCore();
    when(() => core.getProfileOutbounds(any())).thenAnswer(
      (_) async => {
        'proxies': [
          {'name': 'Entry node', 'type': 'ss'},
        ],
      },
    );
    container = ProviderContainer(
      overrides: [
        coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
        currentProfileIdProvider.overrideWithBuild((_, _) => source.id),
      ],
    );
    addTearDown(container.dispose);
    globalState.container = container;
    globalState.packageInfo = PackageInfo(
      appName: 'FlClash',
      packageName: 'com.follow.clash',
      version: '0.0.0',
      buildNumber: '0',
    );
    final profilesSubscription = container.listen(profilesProvider, (_, _) {});
    addTearDown(profilesSubscription.close);
    await container.read(profilesStreamProvider.future);
  });

  Future<void> add() => container
      .read(profilesActionProvider.notifier)
      .addSocks5Chain(
        entryProfileId: source.id,
        exit: Uri.parse('socks5://exit.example.com:1080'),
        username: 'user',
        password: 'p@ss:word',
      );

  test(
    'creates a selectable chain with a SOCKS5 exit in the runtime profile',
    () async {
      final created = Completer<Profile>();
      final subscription = container.listen(profilesProvider, (_, profiles) {
        final chain = profiles
            .where((profile) => profile.type == ProfileType.custom)
            .firstOrNull;
        if (chain != null && !created.isCompleted) created.complete(chain);
      });
      addTearDown(subscription.close);

      await add();
      final profile = await created.future.timeout(const Duration(seconds: 5));
      final setup = await container.read(setupStateProvider(profile.id).future);
      final runtime = await container
          .read(setupActionProvider.notifier)
          .getProfile(setupState: setup, patchConfig: const PatchClashConfig());
      final config = loadYaml(runtime.yaml) as Map;
      final entry = currentAppLocalizations.socks5ChainEntryGroup;
      final exitName = profile.realLabel;

      expect(container.read(currentProfileIdProvider), source.id);
      expect(await store.profilesDao.get(source.id), source);
      expect(profile.currentGroupName, entry);
      expect(config['proxies'], [
        {
          'name': exitName,
          'type': 'socks5',
          'server': 'exit.example.com',
          'port': 1080,
          'username': 'user',
          'password': 'p@ss:word',
          'dialer-proxy': entry,
        },
      ]);
      expect(config['proxy-groups'], [
        {
          'name': entry,
          'type': 'select',
          'use': [source.realLabel],
          'empty-fallback': 'REJECT',
        },
        {
          'name': 'GLOBAL',
          'type': 'select',
          'proxies': [exitName],
          'hidden': true,
        },
      ]);
      expect(
        config['proxy-providers'][source.realLabel]['path'],
        (await source.file).path,
      );
      expect(config['rules'], ['MATCH,GLOBAL']);
    },
  );

  test('a profile with no own proxy nodes adds nothing', () async {
    when(() => core.getProfileOutbounds(any())).thenAnswer(
      (_) async => {
        'proxies': <Object>[],
        'proxy-groups': [
          {'name': 'Group', 'type': 'select'},
        ],
      },
    );

    await expectLater(add(), throwsA(isA<MessageException>()));

    expect(await store.profilesDao.query().get(), [source]);
    expect(await store.customProxiesDao.query().get(), isEmpty);
  });

  test('a failed write rolls back the chain and a retry saves it', () async {
    await store.customStatement('''
      CREATE TRIGGER fail_chain_rule BEFORE INSERT ON rules
      BEGIN SELECT RAISE(ABORT, 'test write failure'); END
    ''');

    await expectLater(add(), throwsA(anything));

    expect(await store.profilesDao.query().get(), [source]);
    expect(await store.customProxiesDao.query().get(), isEmpty);
    expect(await store.proxyGroupsDao.names().get(), isEmpty);
    expect(await store.select(store.proxyDialers).get(), isEmpty);

    await store.customStatement('DROP TRIGGER fail_chain_rule');
    await add();

    expect(await store.profilesDao.query().get(), hasLength(2));
    expect(await store.customProxiesDao.query().get(), hasLength(1));
  });
}
