import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// Current-user Windows DPAPI protection for secrets shared by GUI and worker.
///
/// The encrypted bytes can be decrypted only by the same Windows user profile.
class WindowsDpapi {
  WindowsDpapi._();

  static final DynamicLibrary _crypt32 = DynamicLibrary.open('crypt32.dll');
  static final DynamicLibrary _kernel32 = DynamicLibrary.open('kernel32.dll');

  static final _protect = _crypt32
      .lookupFunction<_CryptProtectDataNative, _CryptProtectDataDart>(
        'CryptProtectData',
      );
  static final _unprotect = _crypt32
      .lookupFunction<_CryptUnprotectDataNative, _CryptUnprotectDataDart>(
        'CryptUnprotectData',
      );
  static final _localFree = _kernel32
      .lookupFunction<_LocalFreeNative, _LocalFreeDart>('LocalFree');

  static Uint8List protect(Uint8List clearText) {
    _ensureWindows();
    final input = calloc<_DataBlob>();
    final output = calloc<_DataBlob>();
    final inputBytes = calloc<Uint8>(clearText.length);
    try {
      inputBytes.asTypedList(clearText.length).setAll(0, clearText);
      input.ref
        ..cbData = clearText.length
        ..pbData = inputBytes;
      final ok = _protect(
        input,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        1, // CRYPTPROTECT_UI_FORBIDDEN
        output,
      );
      if (ok == 0) throw _lastError('CryptProtectData');
      return Uint8List.fromList(
        output.ref.pbData.asTypedList(output.ref.cbData),
      );
    } finally {
      if (output.ref.pbData != nullptr) _localFree(output.ref.pbData.cast());
      calloc.free(inputBytes);
      calloc.free(input);
      calloc.free(output);
    }
  }

  static Uint8List unprotect(Uint8List cipherText) {
    _ensureWindows();
    final input = calloc<_DataBlob>();
    final output = calloc<_DataBlob>();
    final inputBytes = calloc<Uint8>(cipherText.length);
    try {
      inputBytes.asTypedList(cipherText.length).setAll(0, cipherText);
      input.ref
        ..cbData = cipherText.length
        ..pbData = inputBytes;
      final ok = _unprotect(
        input,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        1, // CRYPTPROTECT_UI_FORBIDDEN
        output,
      );
      if (ok == 0) throw _lastError('CryptUnprotectData');
      return Uint8List.fromList(
        output.ref.pbData.asTypedList(output.ref.cbData),
      );
    } finally {
      if (output.ref.pbData != nullptr) _localFree(output.ref.pbData.cast());
      calloc.free(inputBytes);
      calloc.free(input);
      calloc.free(output);
    }
  }

  static void _ensureWindows() {
    if (!Platform.isWindows) {
      throw UnsupportedError('Защита DPAPI доступна только в Windows.');
    }
  }

  static StateError _lastError(String operation) =>
      StateError('$operation завершилась ошибкой Windows: ${_getLastError()}');

  static int _getLastError() => _kernel32
      .lookupFunction<Uint32 Function(), int Function()>('GetLastError')();
}

final class _DataBlob extends Struct {
  @Uint32()
  external int cbData;

  external Pointer<Uint8> pbData;
}

typedef _CryptProtectDataNative = Int32 Function(
  Pointer<_DataBlob>,
  Pointer<Utf16>,
  Pointer<_DataBlob>,
  Pointer<Void>,
  Pointer<Void>,
  Uint32,
  Pointer<_DataBlob>,
);
typedef _CryptProtectDataDart = int Function(
  Pointer<_DataBlob>,
  Pointer<Utf16>,
  Pointer<_DataBlob>,
  Pointer<Void>,
  Pointer<Void>,
  int,
  Pointer<_DataBlob>,
);

typedef _CryptUnprotectDataNative = Int32 Function(
  Pointer<_DataBlob>,
  Pointer<Pointer<Utf16>>,
  Pointer<_DataBlob>,
  Pointer<Void>,
  Pointer<Void>,
  Uint32,
  Pointer<_DataBlob>,
);
typedef _CryptUnprotectDataDart = int Function(
  Pointer<_DataBlob>,
  Pointer<Pointer<Utf16>>,
  Pointer<_DataBlob>,
  Pointer<Void>,
  Pointer<Void>,
  int,
  Pointer<_DataBlob>,
);
typedef _LocalFreeNative = Pointer<Void> Function(Pointer<Void>);
typedef _LocalFreeDart = Pointer<Void> Function(Pointer<Void>);
