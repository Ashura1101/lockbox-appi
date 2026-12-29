import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lockbox_mobile/core/lifecycle/app_lifecycle_observer.dart';

void main() {
  test('no bloquea si la app regresa antes del umbral', () {
    int lockCalls = 0;
    final observer = LockboxLifecycleObserver(onLock: () => lockCalls++);

    // Simular que va a background (por ejemplo, prompt biométrico de local_auth)
    observer.didChangeAppLifecycleState(AppLifecycleState.inactive);
    observer.didChangeAppLifecycleState(AppLifecycleState.paused);

    // Regresa de inmediato
    observer.didChangeAppLifecycleState(AppLifecycleState.resumed);

    expect(lockCalls, equals(0));
  });

  test('asigna 30 segundos en móvil y 10 minutos en escritorio por defecto', () {
    expect(
      LockboxLifecycleObserver.defaultLockThresholdForPlatform(
        TargetPlatform.android,
      ),
      equals(const Duration(seconds: 30)),
    );
    expect(
      LockboxLifecycleObserver.defaultLockThresholdForPlatform(
        TargetPlatform.iOS,
      ),
      equals(const Duration(seconds: 30)),
    );
    expect(
      LockboxLifecycleObserver.defaultLockThresholdForPlatform(
        TargetPlatform.windows,
      ),
      equals(const Duration(minutes: 10)),
    );
  });

  test('móvil (30s): no bloquea a los 29s y sí bloquea a los 31s', () {
    var now = DateTime(2026, 12, 29, 19, 0, 0);
    int lockCalls = 0;
    final observer = LockboxLifecycleObserver(
      onLock: () => lockCalls++,
      lockThreshold: LockboxLifecycleObserver.mobileLockThreshold,
      nowProvider: () => now,
    );

    observer.didChangeAppLifecycleState(AppLifecycleState.paused);
    now = now.add(const Duration(seconds: 29));
    observer.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(lockCalls, equals(0));

    observer.didChangeAppLifecycleState(AppLifecycleState.paused);
    now = now.add(const Duration(seconds: 31));
    observer.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(lockCalls, equals(1));
  });

  test('PC (10 min): no bloquea a los 9m59s y sí bloquea a los 10m01s', () {
    var now = DateTime(2026, 12, 29, 19, 0, 0);
    int lockCalls = 0;
    final observer = LockboxLifecycleObserver(
      onLock: () => lockCalls++,
      lockThreshold: LockboxLifecycleObserver.desktopLockThreshold,
      nowProvider: () => now,
    );

    observer.didChangeAppLifecycleState(AppLifecycleState.inactive);
    now = now.add(const Duration(minutes: 9, seconds: 59));
    observer.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(lockCalls, equals(0));

    observer.didChangeAppLifecycleState(AppLifecycleState.inactive);
    now = now.add(const Duration(minutes: 10, seconds: 1));
    observer.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(lockCalls, equals(1));
  });
}
