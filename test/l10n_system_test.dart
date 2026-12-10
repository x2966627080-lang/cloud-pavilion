import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cloudpavilion/config/L10n.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final binding =
      TestWidgetsFlutterBinding.instance.platformDispatcher;

  tearDown(() {
    binding.clearLocaleTestValue();
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('第一次启动、系统是英文 → 界面跟随英文', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    binding.localeTestValue = const Locale('en', 'US');

    await L10n.load();

    expect(L10n.isEn, isTrue);
    expect(L10n.followSystem, isTrue);
  });

  test('第一次启动、系统是中文（含 zh-Hant）→ 中文', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    binding.localeTestValue = const Locale('zh', 'TW');

    await L10n.load();

    expect(L10n.isEn, isFalse);
    expect(L10n.followSystem, isTrue);
  });

  test('系统是德语这种没有词条的语言 → 退回英文（不是中文）', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    binding.localeTestValue = const Locale('de', 'DE');

    await L10n.load();

    expect(L10n.isEn, isTrue);
  });

  test('用户手动选过中文后，即使系统是英文也不改', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{'appLang': 'zh'});
    binding.localeTestValue = const Locale('en', 'US');

    await L10n.load();

    expect(L10n.isEn, isFalse);
    expect(L10n.followSystem, isFalse);

    // 系统语言在运行中变了也不跟着换
    binding.localeTestValue = const Locale('ja', 'JP');
    L10n.onSystemLocaleChanged();
    expect(L10n.isEn, isFalse);
  });

  test('切回「跟随系统」后，恢复跟着系统走并清掉偏好', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{'appLang': 'en'});
    binding.localeTestValue = const Locale('zh', 'CN');
    await L10n.load();
    expect(L10n.isEn, isTrue);
    expect(L10n.followSystem, isFalse);

    await L10n.setFollowSystem();

    expect(L10n.isEn, isFalse);
    expect(L10n.followSystem, isTrue);
    final sp = await SharedPreferences.getInstance();
    expect(sp.getString('appLang') ?? '', '');
  });

  test('跟随系统时，运行中切语言立刻生效', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    binding.localeTestValue = const Locale('zh', 'CN');
    await L10n.load();
    expect(L10n.isEn, isFalse);

    binding.localeTestValue = const Locale('en', 'US');
    L10n.onSystemLocaleChanged();
    expect(L10n.isEn, isTrue);
  });
}
