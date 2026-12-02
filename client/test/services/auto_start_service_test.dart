import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slowlight/services/auto_start_service.dart';

class FakeStartup {
  bool enabled = false;
  bool writeResult = true;
  bool applyWrite = true;
  bool readFails = false;
  int setups = 0;
  int enables = 0;
  int disables = 0;

  AutoStartService service() => AutoStartService.forTesting(
        setup: () { setups++; },
        read: () async {
          if (readFails) throw StateError('registry unavailable');
          return enabled;
        },
        enable: () async {
          enables++;
          if (writeResult && applyWrite) enabled = true;
          return writeResult;
        },
        disable: () async {
          disables++;
          if (writeResult && applyWrite) enabled = false;
          return writeResult;
        },
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const key = 'auto_start_enabled';

  test('Windows Run command quotes the executable; other platforms do not', () {
    const exe = r'C:\Program Files\Slowlight\slowlight.exe';
    expect(autoStartAppPath(exe, windows: true), '"$exe"');
    expect(autoStartAppPath('/opt/slowlight', windows: false), '/opt/slowlight');
  });

  test('repairs previously enabled startup once and respects later OS disable',
      () async {
    SharedPreferences.setMockInitialValues({key: true});
    final backend = FakeStartup();
    final service = backend.service();
    await Future.wait([service.init(), service.init()]);
    expect(backend.setups, 1);
    expect(backend.enables, 1);
    expect(await service.isEnabled(), isTrue);
    expect((await SharedPreferences.getInstance()).containsKey(key), isFalse);

    backend.enabled = false;
    expect(await service.isEnabled(), isFalse);
    expect(await backend.service().isEnabled(), isFalse);
    expect(backend.enables, 1);
  });

  test('new installation and legacy off do not enable startup', () async {
    for (final values in [<String, Object>{}, <String, Object>{key: false}]) {
      SharedPreferences.setMockInitialValues(values);
      final backend = FakeStartup();
      expect(await backend.service().isEnabled(), isFalse);
      expect(backend.enables, 0);
    }
  });

  test('existing valid OS registration is not rewritten', () async {
    SharedPreferences.setMockInitialValues({key: true});
    final backend = FakeStartup()..enabled = true;
    expect(await backend.service().isEnabled(), isTrue);
    expect(backend.enables, 0);
    expect((await SharedPreferences.getInstance()).containsKey(key), isFalse);
  });

  test('failed legacy repair is not reported enabled and retries next launch',
      () async {
    SharedPreferences.setMockInitialValues({key: true});
    final backend = FakeStartup()..writeResult = false;
    expect(await backend.service().isEnabled(), isFalse);
    expect((await SharedPreferences.getInstance()).getBool(key), isTrue);
    backend.writeResult = true;
    expect(await backend.service().isEnabled(), isTrue);
    expect(backend.enables, 2);
  });

  test('explicit changes must succeed and match the OS readback', () async {
    SharedPreferences.setMockInitialValues({});
    final backend = FakeStartup();
    final service = backend.service();

    backend.writeResult = false;
    expect(await service.enable(), isFalse);
    backend.writeResult = true;
    backend.applyWrite = false;
    expect(await service.enable(), isFalse);
    backend.applyWrite = true;
    expect(await service.enable(), isTrue);
    expect(await service.isEnabled(), isTrue);

    backend.writeResult = false;
    expect(await service.disable(), isFalse);
    backend.writeResult = true;
    backend.applyWrite = false;
    expect(await service.disable(), isFalse);
    expect(await service.isEnabled(), isTrue);
    backend.applyWrite = true;
    expect(await service.disable(), isTrue);
    expect(await service.isEnabled(), isFalse);
  });

  test('explicit disable cancels pending legacy repair', () async {
    SharedPreferences.setMockInitialValues({key: true});
    final backend = FakeStartup()..writeResult = false;
    final service = backend.service();
    await service.init();
    backend.writeResult = true;
    expect(await service.disable(), isTrue);
    expect((await SharedPreferences.getInstance()).containsKey(key), isFalse);
    expect(await backend.service().isEnabled(), isFalse);
  });

  test('read errors are not represented as a disabled registration', () async {
    SharedPreferences.setMockInitialValues({});
    final backend = FakeStartup()..readFails = true;
    final service = backend.service();
    await expectLater(service.isEnabled(), throwsStateError);
    expect(await service.toggle(), isFalse);
    expect(backend.enables, 0);
  });
}
