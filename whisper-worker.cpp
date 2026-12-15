// SPDX-License-Identifier: MIT
#include <whisper.h>
#include <ggml-backend.h>
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <poll.h>
#include <string>
#include <vector>

// Node sends only a zero-length cancellation frame while we decode a window.
static bool cancelled(void *) {
    pollfd input{0, POLLIN, 0};
    return poll(&input, 1, 0) > 0;
}

int main(int argc, char **argv) {
    if (argc != 3 && argc != 4) return 1;
    setvbuf(stdin, nullptr, _IONBF, 0); // Keep cancellation bytes visible to poll().
    ggml_backend_load_all();
    auto config = whisper_context_default_params();
    config.use_gpu = argc == 4; // Node retries on CPU if Metal fails, e.g. in a sandbox.
    auto *ctx = whisper_init_from_file_with_params(argv[1], config);
    if (!ctx) return 1;
    auto params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    params.language = argv[2];
    params.no_context = params.no_timestamps = true;
    params.print_progress = params.print_realtime = params.print_timestamps = false;
    params.greedy.best_of = 1;
    params.temperature_inc = 0;
    params.abort_callback = cancelled;
    // Warm up once so the first real utterance is not slow.
    std::vector<float> silence(16000);
    params.audio_ctx = 512;
    if (whisper_full(ctx, params, silence.data(), silence.size()) != 0) return 1;
    puts("ready");
    fflush(stdout);

    uint32_t bytes;
    while (fread(&bytes, sizeof(bytes), 1, stdin) == 1) {
        if (!bytes) continue;
        if (bytes % 2 || bytes > 32000 * 30) return 1;
        std::vector<int16_t> pcm(bytes / 2);
        if (fread(pcm.data(), 1, bytes, stdin) != bytes) break;
        std::vector<float> samples(pcm.size());
        std::transform(pcm.begin(), pcm.end(), samples.begin(), [](int16_t v){ return v / 32768.f; });
        // Whisper reads 50 context frames per second. Allow padding for short windows.
        params.audio_ctx = std::clamp(int(pcm.size() / 320) + 128, 512, 1500);
        std::string text;
        if (whisper_full(ctx, params, samples.data(), samples.size()) != 0) {
            if (!cancelled(nullptr)) return 1;
        } else {
            for (int i = 0; i < whisper_full_n_segments(ctx); ++i)
                text += whisper_full_get_segment_text(ctx, i);
        }
        for (char &c : text) if (c == '\n' || c == '\r') c = ' ';
        puts(text.c_str());
        fflush(stdout);
    }
    whisper_free(ctx);
}
