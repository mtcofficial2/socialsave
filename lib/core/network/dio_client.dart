import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:social_save/core/config/build_flags.dart';
import 'package:social_save/core/constants/app_constants.dart';
import 'package:social_save/core/config/env_config.dart';
import 'package:social_save/core/engine/local_engine.dart';
import 'package:social_save/core/errors/error_mapper.dart';
import 'package:social_save/core/errors/exceptions.dart';

class DioClient {
  DioClient({
    Dio? dio,
    ErrorMapper errorMapper = const ErrorMapper(),
    String? baseUrl,
  })  : _errorMapper = errorMapper,
        _dio = dio ??
            Dio(
              BaseOptions(
                baseUrl: baseUrl ?? EnvConfig.apiBaseUrl,
                connectTimeout: Duration(
                  seconds: EnvConfig.analyzeTimeoutSeconds,
                ),
                receiveTimeout: Duration(
                  seconds: EnvConfig.analyzeTimeoutSeconds,
                ),
                sendTimeout: Duration(seconds: EnvConfig.analyzeTimeoutSeconds),
                headers: {
                  'Accept': 'application/json',
                  'Content-Type': 'application/json',
                  'X-SocialSave-Version': AppConstants.appVersion,
                  if (EnvConfig.hasApiKey)
                    'Authorization': 'Bearer ${EnvConfig.apiKey}',
                },
              ),
            ) {
    _dio.interceptors.addAll([
      if (kLocalEngine) _LocalEngineInterceptor(),
      _AuthInterceptor(),
      if (kDebugMode && EnvConfig.enableLogging)
        LogInterceptor(
          requestBody: true,
          responseBody: true,
          logPrint: (object) => debugPrint(object.toString()),
        ),
    ]);
  }

  final Dio _dio;
  final ErrorMapper _errorMapper;

  Dio get raw => _dio;

  Future<Response<T>> get<T>(
    String path, {
    Map<String, dynamic>? query,
    Options? options,
    CancelToken? cancelToken,
  }) {
    return _guard(
      () => _dio.get<T>(
        path,
        queryParameters: query,
        options: options,
        cancelToken: cancelToken,
      ),
    );
  }

  Future<Response<T>> post<T>(
    String path, {
    Object? data,
    Options? options,
    CancelToken? cancelToken,
  }) {
    return _guard(
      () => _dio.post<T>(
        path,
        data: data,
        options: options,
        cancelToken: cancelToken,
      ),
    );
  }

  /// True while we wait for the API to answer: the hosted server waking up,
  /// or (desktop) the bundled engine starting.
  static final ValueNotifier<bool> waking = ValueNotifier<bool>(false);

  static bool _isColdStart(DioException e) {
    final code = e.response?.statusCode;
    return e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        code == 502 ||
        code == 503 ||
        code == 504;
  }

  Future<T> _guard<T>(Future<T> Function() action) async {
    final started = DateTime.now();
    try {
      while (true) {
        try {
          return await action();
        } on DioException catch (error) {
          final waited = DateTime.now().difference(started);
          if (error.type == DioExceptionType.cancel ||
              !_isColdStart(error) ||
              waited > const Duration(seconds: 60)) {
            throw _errorMapper.fromDio(error);
          }
          waking.value = true;
          await Future<void>.delayed(const Duration(seconds: 4));
        }
      }
    } on AppException {
      rethrow;
    } catch (error) {
      throw _errorMapper.fromObject(error);
    } finally {
      waking.value = false;
    }
  }
}

/// Desktop: every request goes to the bundled engine on this PC. Waits for
/// it to start and follows its port if it was restarted.
class _LocalEngineInterceptor extends Interceptor {
  @override
  Future<void> onRequest(RequestOptions options, RequestInterceptorHandler handler) async {
    if (!LocalEngine.status.value.ready) {
      DioClient.waking.value = true;
      await LocalEngine.waitReady();
    }
    options.baseUrl = LocalEngine.baseUrl;
    handler.next(options);
  }
}

class _AuthInterceptor extends Interceptor {
  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    if (EnvConfig.hasApiKey &&
        (options.headers['Authorization'] == null ||
            options.headers['Authorization'].toString().isEmpty)) {
      options.headers['Authorization'] = 'Bearer ${EnvConfig.apiKey}';
    }
    handler.next(options);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    if (err.response?.statusCode == 401) {
      handler.next(
        DioException(
          requestOptions: err.requestOptions,
          response: err.response,
          type: DioExceptionType.badResponse,
          error: const AppException(
            code: AppErrorCode.unauthorized,
            message:
                'The app is not authorized to talk to the backend. Check API configuration.',
            statusCode: 401,
          ),
        ),
      );
      return;
    }
    handler.next(err);
  }
}
