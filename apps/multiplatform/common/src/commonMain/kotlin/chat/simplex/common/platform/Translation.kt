package chat.simplex.common.platform

import chat.simplex.common.model.TranslationEngine

expect fun platformTranslationEngine(): TranslationEngine?

var translationEngine: TranslationEngine? = platformTranslationEngine()
