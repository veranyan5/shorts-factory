import '../config/app_config.dart';
import '../core/env.dart';
import 'claude_provider.dart';
import 'llm_provider.dart';
import 'mock_provider.dart';
import 'ollama_provider.dart';

/// Single place where a provider name becomes an implementation.
/// Adding a vendor later means one new class plus one line here.
LlmProvider createLlmProvider(AppConfig config, Env env) {
  switch (config.llm.provider) {
    case 'claude':
      return ClaudeProvider(
        model: config.llm.claudeModel,
        effort: config.llm.effort,
        timeout: config.network.timeout,
        env: env,
      );
    case 'ollama':
      return OllamaProvider(
        model: config.llm.ollamaModel,
        host: config.llm.ollamaHost,
        timeout: config.network.timeout,
      );
    case 'mock':
      return MockProvider();
    default:
      throw ConfigException('Unknown llm.provider "${config.llm.provider}"');
  }
}
