#include <cstdint>
#include <cstdio>
#include <map>
#include <string>
#include <vector>

#if defined(_WIN32)
#include <fcntl.h>
#include <io.h>
#else
#include <sys/resource.h>
#endif
#if defined(__linux__)
#include <sys/prctl.h>
#endif

#include "translate_kit/translate_kit.h"

static const size_t MAX_FRAME = 1 << 22;
static const size_t MAX_MODELS = 2;

static bool readUInt(uint32_t* n) {
    unsigned char b[4];
    if (std::fread(b, 1, 4, stdin) != 4) return false;
    *n = (uint32_t(b[0]) << 24) | (uint32_t(b[1]) << 16) | (uint32_t(b[2]) << 8) | uint32_t(b[3]);
    return true;
}

static void appendUInt(std::string& out, uint32_t n) {
    out.push_back(char(n >> 24));
    out.push_back(char(n >> 16));
    out.push_back(char(n >> 8));
    out.push_back(char(n));
}

static bool parseStrings(const std::string& frame, std::vector<std::string>* strings) {
    size_t i = 1;
    while (i < frame.size()) {
        if (frame.size() - i < 4) return false;
        const unsigned char* b = reinterpret_cast<const unsigned char*>(frame.data() + i);
        size_t len = (size_t(b[0]) << 24) | (size_t(b[1]) << 16) | (size_t(b[2]) << 8) | size_t(b[3]);
        i += 4;
        if (frame.size() - i < len) return false;
        strings->push_back(frame.substr(i, len));
        i += len;
    }
    return true;
}

static void writeFrame(char status, const std::vector<std::string>& strings) {
    std::string payload(1, status);
    for (const std::string& s : strings) {
        appendUInt(payload, uint32_t(s.size()));
        payload += s;
    }
    std::string header;
    appendUInt(header, uint32_t(payload.size()));
    std::fwrite(header.data(), 1, header.size(), stdout);
    std::fwrite(payload.data(), 1, payload.size(), stdout);
    std::fflush(stdout);
}

static void writeError() {
    writeFrame(1, {tk_last_error()});
}

static void detect(tk_context* ctx, const std::vector<std::string>& args) {
    tk_language_result r = {};
    if (args.size() != 1 || tk_detect_language(ctx, args[0].c_str(), &r) != TK_OK) return writeError();
    std::vector<std::string> result = {r.language, r.is_reliable ? "1" : "0"};
    for (const tk_language_share& share : r.top) {
        if (share.language[0] != '\0') result.push_back(std::string(share.language) + ":" + std::to_string(share.percent));
    }
    writeFrame(0, result);
}

static void translate(tk_context* ctx, std::map<std::string, tk_model*>& models, const std::vector<std::string>& args) {
    if (args.size() < 5) return writeError();
    size_t vocabCount = args[4] == "2" ? 2 : 1;
    if (args.size() < 5 + vocabCount) return writeError();
    const std::string key = args[0] + "-" + args[1];
    tk_model* model = nullptr;
    auto found = models.find(key);
    if (found != models.end()) {
        model = found->second;
    } else {
        if (models.size() >= MAX_MODELS) {
            for (auto& m : models) tk_model_close(m.second);
            models.clear();
        }
        const char* vocabs[2] = {args[5].c_str(), vocabCount == 2 ? args[6].c_str() : nullptr};
        tk_model_spec spec = {};
        spec.source_lang = args[0].c_str();
        spec.target_lang = args[1].c_str();
        spec.model_path = args[2].c_str();
        spec.shortlist_path = args[3].c_str();
        spec.vocab_paths = vocabs;
        spec.vocab_count = vocabCount;
        spec.num_workers = 1;
        if (tk_load_model(ctx, &spec, &model) != TK_OK) return writeError();
        models[key] = model;
    }
    std::vector<const char*> inputs;
    for (size_t i = 5 + vocabCount; i < args.size(); i++) inputs.push_back(args[i].c_str());
    std::vector<tk_translation_result> results(inputs.size());
    if (!inputs.empty() && tk_translate_batch(model, inputs.data(), inputs.size(), 0, results.data()) != TK_OK) return writeError();
    std::vector<std::string> texts;
    for (tk_translation_result& r : results) {
        texts.push_back(r.text != nullptr ? r.text : "");
        tk_translation_result_free(&r);
    }
    writeFrame(0, texts);
}

static void decompress(const std::vector<std::string>& args) {
    if (args.size() != 2 || tk_decompress_zstd(args[0].c_str(), args[1].c_str()) != TK_OK) return writeError();
    writeFrame(0, {});
}

int main() {
#if defined(_WIN32)
    _setmode(_fileno(stdin), _O_BINARY);
    _setmode(_fileno(stdout), _O_BINARY);
#else
    struct rlimit noCore = {0, 0};
    setrlimit(RLIMIT_CORE, &noCore);
#endif
#if defined(__linux__)
    prctl(PR_SET_DUMPABLE, 0);
#endif
    tk_context* ctx = nullptr;
    if (tk_init(&ctx) != TK_OK) return 1;
    std::map<std::string, tk_model*> models;
    uint32_t size;
    while (readUInt(&size)) {
        if (size == 0 || size > MAX_FRAME) return 1;
        std::string frame(size, '\0');
        if (std::fread(&frame[0], 1, size, stdin) != size) return 1;
        std::vector<std::string> args;
        if (!parseStrings(frame, &args)) return 1;
        switch (frame[0]) {
            case 'D': detect(ctx, args); break;
            case 'T': translate(ctx, models, args); break;
            case 'Z': decompress(args); break;
            default: return 1;
        }
    }
    return 0;
}
