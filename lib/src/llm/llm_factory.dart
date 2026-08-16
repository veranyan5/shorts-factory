import '../config/app_config.dart';
import '../core/env.dart';
import 'claude_provider.dart';
import 'gemini_provider.dart';
import 'llm_provider.dart';
import 'mock_provider.dart';
import 'ollama_provider.dart';

/// Single place where a provider name becomes an implementation.
/// Adding a vendor later means one new class plus one line here.
LlmProvider createLlmProvider(AppConfig config, Env env) =>
    _provider(config.llm.provider, config, env,
        claudeModel: config.llm.claudeModel,
        ollamaModel: config.llm.ollamaModel,
        geminiModel: config.llm.geminiModel);

/// The backend that picks stock clips.
///
/// The most frequent call in a run and the least demanding one, so it is
/// worth being able to send it somewhere cheaper than the writer.
LlmProvider createFootageProvider(AppConfig config, Env env) => _provider(
      config.footage.provider,
      config,
      env,
      claudeModel: config.footage.claudeModel,
      ollamaModel: config.footage.ollamaModel,
      geminiModel: config.footage.geminiModel,
    );

/// The backend that judges the facts, which is deliberately not the one that
/// wrote the text. Null when fact checking is switched off.
LlmProvider? createFactCheckProvider(AppConfig config, Env env) {
  if (!config.factCheck.enabled) return null;
  return _provider(config.factCheck.provider, config, env,
      claudeModel: config.factCheck.claudeModel,
      ollamaModel: config.factCheck.ollamaModel,
      geminiModel: config.factCheck.geminiModel);
}

LlmProvider _provider(
  String name,
  AppConfig config,
  Env env, {
  required String claudeModel,
  required String ollamaModel,
  required String geminiModel,
}) {
  switch (name) {
    case 'claude':
      return ClaudeProvider(
        model: claudeModel,
        effort: config.llm.effort,
        timeout: config.network.timeout,
        env: env,
      );
    case 'gemini':
      return GeminiProvider(
        model: geminiModel,
        timeout: config.network.timeout,
        env: env,
      );
    case 'ollama':
      return OllamaProvider(
        model: ollamaModel,
        host: config.llm.ollamaHost,
        timeout: config.network.timeout,
      );
    case 'mock':
      return MockProvider();
    default:
      throw ConfigException('Unknown provider "$name"');
  }
}
