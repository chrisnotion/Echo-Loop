import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../providers/learning_settings_provider.dart'
    show sharedPreferencesProvider;
import '../../../services/app_logger.dart';
import '../../../utils/provider_override_error.dart';
import '../models/custom_ai_settings.dart';
import '../services/custom_ai_service.dart';

const _kOpenAiEnabled = 'custom_ai_openai_enabled';
const _kOpenAiBaseUrl = 'custom_ai_openai_base_url';
const _kOpenAiApiKey = 'custom_ai_openai_api_key';
const _kOpenAiModel = 'custom_ai_openai_model';
const _kDeepgramEnabled = 'custom_ai_deepgram_enabled';
const _kDeepgramApiKey = 'custom_ai_deepgram_api_key';
const _kDeepgramModel = 'custom_ai_deepgram_model';

/// 自定义 AI 设置控制器。
///
/// 优先从主入口注入的 [sharedPreferencesProvider] 同步读取，避免冷启动首帧或
/// Provider 重建时返回空默认配置而触发误覆写；持久化写入采用串行队列保证顺序。
class CustomAiSettingsNotifier extends Notifier<CustomAiSettings> {
  int _loadGeneration = 0;
  bool _hasLocalMutation = false;
  Future<void> _writeQueue = Future<void>.value();

  @override
  CustomAiSettings build() {
    final generation = ++_loadGeneration;
    _hasLocalMutation = false;
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      return _readFromPrefs(prefs);
    } catch (error) {
      if (!isProviderNotOverriddenError(error)) rethrow;
      unawaited(_loadFromPrefsAsync(generation));
      return const CustomAiSettings();
    }
  }

  CustomAiSettings _readFromPrefs(SharedPreferences prefs) {
    final openAiBaseUrl = prefs.getString(_kOpenAiBaseUrl);
    final openAiModel = prefs.getString(_kOpenAiModel);
    final deepgramModel = prefs.getString(_kDeepgramModel);
    return CustomAiSettings(
      openAiEnabled: prefs.getBool(_kOpenAiEnabled) ?? true,
      openAiBaseUrl:
          (openAiBaseUrl != null && openAiBaseUrl.trim().isNotEmpty)
              ? openAiBaseUrl
              : 'https://api.openai.com/v1',
      openAiApiKey: prefs.getString(_kOpenAiApiKey) ?? '',
      openAiModel: (openAiModel != null && openAiModel.trim().isNotEmpty)
          ? openAiModel
          : 'gpt-4o-mini',
      deepgramEnabled: prefs.getBool(_kDeepgramEnabled) ?? true,
      deepgramApiKey: prefs.getString(_kDeepgramApiKey) ?? '',
      deepgramModel:
          (deepgramModel != null && deepgramModel.trim().isNotEmpty)
              ? deepgramModel
              : 'nova-2',
    );
  }

  Future<void> _loadFromPrefsAsync(int generation) async {
    final prefs = await SharedPreferences.getInstance();
    // 防止已过期的加载或本地用户新编辑被旧异步结果覆盖。
    if (!ref.mounted || generation != _loadGeneration || _hasLocalMutation) {
      return;
    }
    state = _readFromPrefs(prefs);
  }

  Future<SharedPreferences> _resolvePrefs() async {
    try {
      return ref.read(sharedPreferencesProvider);
    } catch (error) {
      if (!isProviderNotOverriddenError(error)) rethrow;
      return SharedPreferences.getInstance();
    }
  }

  Future<void> updateSettings(CustomAiSettings newSettings) {
    _hasLocalMutation = true;
    state = newSettings;
    final task = _writeQueue.then((_) => _persistSettings(newSettings));
    _writeQueue = task.catchError((_) {});
    return task;
  }

  Future<void> _persistSettings(CustomAiSettings newSettings) async {
    try {
      final prefs = await _resolvePrefs();
      await prefs.setBool(_kOpenAiEnabled, newSettings.openAiEnabled);
      await prefs.setString(_kOpenAiBaseUrl, newSettings.openAiBaseUrl);
      await prefs.setString(_kOpenAiApiKey, newSettings.openAiApiKey);
      await prefs.setString(_kOpenAiModel, newSettings.openAiModel);
      await prefs.setBool(_kDeepgramEnabled, newSettings.deepgramEnabled);
      await prefs.setString(_kDeepgramApiKey, newSettings.deepgramApiKey);
      await prefs.setString(_kDeepgramModel, newSettings.deepgramModel);
    } catch (error, stackTrace) {
      AppLogger.log('CustomAi', '保存配置失败: $error\n$stackTrace');
      rethrow;
    }
  }

  /// 测试 OpenAI 连接
  Future<String> testOpenAi() async {
    return CustomAiService.testOpenAiConnection(
      baseUrl: state.openAiBaseUrl,
      apiKey: state.openAiApiKey,
      model: state.openAiModel,
    );
  }

  /// 测试 Deepgram 连接
  Future<String> testDeepgram() async {
    return CustomAiService.testDeepgramConnection(
      apiKey: state.deepgramApiKey,
    );
  }
}

final customAiSettingsProvider =
    NotifierProvider<CustomAiSettingsNotifier, CustomAiSettings>(
  CustomAiSettingsNotifier.new,
);

/// 自定义 AI 服务实例提供者
final customAiServiceProvider = Provider<CustomAiService>((ref) {
  final settings = ref.watch(customAiSettingsProvider);
  return CustomAiService(settings);
});
