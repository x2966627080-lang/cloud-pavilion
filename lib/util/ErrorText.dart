import 'package:dio/dio.dart';
import 'package:cloudpavilion/exception/BusinessException.dart';

/// 将异常转为简短的中文错误文本，用于上传 / 下载失败与全局异常提示。
///
/// 这是**全应用唯一的错误文案出口**：全局 [AppExceptionHandle] 与各页面
/// 的局部提示都走这里，避免两套映射表（如服务端英文措辞只在一处被中文化）。
String errorText(Object e, String fallback) {
  if (e is BusinessException) {
    // 非 0 业务码：服务端 msg 优先，缺失时用 code 兜底
    final m = e.message?.trim() ?? '';
    return m.isEmpty ? '请求失败 (code: ${e.code})' : _localizeServerMsg(m);
  }
  if (e is DioException) {
    final resp = e.response;
    if (resp != null) {
      // 业务码 401 由拦截器转成 DioException 抛出，提示语面向用户更准确
      final body = resp.data;
      if (body is Map && body['code'] == 401) return '登录已过期，请重新登录';
      if (body is Map &&
          body['msg'] != null &&
          body['msg'].toString().isNotEmpty) {
        return _localizeServerMsg(body['msg'].toString());
      }
      if (body is String && body.isNotEmpty) {
        // 503 / 502 这类网关错误返回的是一整页 HTML（nginx 默认页），
        // 直接甩给用户就是一屏标签；统一换成简短的中文状态说明。
        if (_looksLikeHtml(body) || (resp.statusCode ?? 0) >= 500) {
          return httpStatusText(resp.statusCode);
        }
        return _localizeServerMsg(
            body.length > 120 ? '${body.substring(0, 120)}…' : body);
      }
      return httpStatusText(resp.statusCode);
    }
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return '网络超时';
      case DioExceptionType.badCertificate:
        return '证书校验失败';
      case DioExceptionType.badResponse:
        return '服务器响应异常';
      case DioExceptionType.connectionError:
        return '网络连接失败';
      case DioExceptionType.cancel:
        return '已取消';
      case DioExceptionType.unknown:
        return '网络错误';
    }
  }
  if (e is FormatException) {
    final m = e.message.toString();
    return m.isEmpty ? fallback : _localizeServerMsg(m);
  }
  // 去除 DebugReportException / NotLoginException / 其它异常的前缀，展示为中文
  final msg = _localizeServerMsg(e
      .toString()
      .replaceFirst('MyException: ', '')
      .replaceFirst('Exception: ', '')
      .replaceFirst('DioException: ', ''));
  return msg.isEmpty ? fallback : msg;
}

/// 响应体是不是 HTML（nginx / 网关错误页、登录门户页等）
bool _looksLikeHtml(String body) {
  final t = body.trimLeft().toLowerCase();
  return t.startsWith('<') || t.contains('<html') || t.contains('<body');
}

/// HTTP 状态码 → 面向用户的中文说明。
///
/// 5xx 基本都是服务端 / 反代的问题，提示「稍后再试」即可，不要暴露内部细节。
String httpStatusText(int? code) {
  switch (code) {
    case 401:
      return '登录已过期，请重新登录';
    case 403:
      return '没有权限（403）';
    case 404:
      return '资源不存在（404）';
    case 408:
      return '请求超时（408），请稍后再试';
    case 413:
      return '文件太大，服务器拒收（413）';
    case 429:
      return '请求太频繁（429），请稍后再试';
    case 500:
      return '服务器内部错误（500），请稍后再试';
    case 502:
    case 504:
      return '服务器暂时没响应（$code），请稍后再试';
    case 503:
      return '服务器暂时不可用（503），请稍后再试';
  }
  if (code != null && code >= 500) return '服务器暂时不可用（$code），请稍后再试';
  if (code == null) return '请求失败';
  return '请求失败（$code）';
}

/// 将服务端返回的英文 / 原始错误映射为明确的中文提示。
/// 已支持中文的提示（如「同名对象已存在」）原样保留，避免画蛇添足。
String _localizeServerMsg(String m) {
  if (m.contains('同名')) return m; // 已是清晰中文
  final lower = m.toLowerCase();
  // 覆盖 Cloudreve 的常见英文措辞（如 "Object existed" / "already exist" /
  // "file with the same name ..."），统一转成简洁中文
  if (lower.contains('same name') ||
      lower.contains('object existed') ||
      lower.contains('object exists') ||
      lower.contains('file existed') ||
      lower.contains('file exists') ||
      lower.contains('name existed') ||
      lower.contains('already exist') ||
      lower.contains('duplicate')) {
    return '目标位置已存在同名文件';
  }
  return m;
}