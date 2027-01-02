// Accelerate implementation of Android BitChord's StemSeparator and StemCut (GPL-3.0).
#include <KaraokeDSP.h>
#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <new>

namespace {
constexpr int N = 4096, hop = 1024, bins = N/2 + 1, columns = 338;
constexpr int plane = bins * columns, padded = (columns - 1) * hop;
constexpr double modelRate = 44100;
struct Transform {
    FFTSetup setup = vDSP_create_fftsetup(12, kFFTRadix2);
    float re[N], im[N];
    ~Transform() { if (setup) vDSP_destroy_fftsetup(setup); }
    void run(FFTDirection direction) {
        DSPSplitComplex data{re, im};
        vDSP_fft_zip(setup, &data, 1, 12, direction);
    }
};
}

// SCNet expects centered, reflect-padded rectangular frames with a unitary transform.
// Normalization is shared across the real and imaginary planes of both channels.
bool bc_stem_input(const float *left, const float *right, int count, float *input, float *mean, float *sigma) {
    Transform fft;
    if (!fft.setup || count < 1 || count > padded) return false;
    for (int c = 0; c < 2; ++c) {
        const auto *x = c ? right : left;
        for (int f = 0; f < columns; ++f) {
            for (int i = 0; i < N; ++i) {
                int j = std::abs(f * hop - N/2 + i);
                if (j >= padded) j = 2 * padded - 2 - j;
                fft.re[i] = j < count ? x[j] : 0;
            }
            std::fill_n(fft.im, N, 0.f);
            fft.run(FFT_FORWARD);
            for (int k = 0; k < bins; ++k) {
                int index = c * 2 * plane + k * columns + f;
                input[index] = fft.re[k] / 64.f;
                input[index + plane] = fft.im[k] / 64.f;
            }
        }
    }
    double sum = 0, squares = 0;
    for (int i = 0; i < 4 * plane; ++i) sum += input[i];
    *mean = sum / (4 * plane);
    for (int i = 0; i < 4 * plane; ++i) {
        double d = input[i] - *mean;
        squares += d * d;
    }
    *sigma = std::sqrt(squares / (4 * plane - 1));
    if (!std::isfinite(*sigma)) return false;
    float scale = 1.f / (1e-5f + *sigma);
    for (int i = 0; i < 4 * plane; ++i) input[i] = (input[i] - *mean) * scale;
    return true;
}

bool bc_stem_shares(const float *output, float mean, float sigma, int frames, uint8_t *shares) {
    if (frames <= 0 || frames > columns) return false;
    for (int c = 0; c < 2; ++c) {
        for (int k = 0; k < bins; ++k) {
            for (int f = 0; f < frames; ++f) {
                float total = 0, power[4];
                for (int s = 0; s < 4; ++s) {
                    int i = (4*s + 2*c) * plane + k * columns + f;
                    float re = output[i] * sigma + mean, im = output[i + plane] * sigma + mean;
                    total += power[s] = re * re + im * im;
                }
                if (!std::isfinite(total)) return false;
                auto *dst = shares + ((f * 2 + c) * bins + k) * 4;
                for (int s = 0; s < 4; ++s)
                    dst[s] = total > 0 ? uint8_t(255.f * (power[s] / total) + 0.5f) : 64;
            }
        }
    }
    return true;
}

struct BCStemMixer {
    Transform fft;
    float window[N], history[2][N], sum[2][N], ready[2][hop], gain[4];
    int filled, wet, priming, blend;
    BCStemMixer() { vDSP_hann_window(window, N, vDSP_HANN_DENORM); bc_stem_reset(this); }

    void frame(const uint8_t *mask, double rate, const float *levels) {
        bool unity = true;
        for (int s = 0; s < 4; ++s) {
            float delta = levels[s] - gain[s];
            gain[s] = std::abs(delta) < 0.01f ? levels[s] : gain[s] + delta * 0.5f;
            unity &= gain[s] == 1.f;
        }
        if (mask && !unity) wet = N / hop;
        for (int c = 0; c < 2; ++c) {
            float *x = history[c], *acc = sum[c];
            if (mask && !unity) {
                vDSP_vmul(x, 1, window, 1, fft.re, 1, N);
                std::fill_n(fft.im, N, 0.f);
                fft.run(FFT_FORWARD);
                for (int k = 0; k < bins; ++k) {
                    int bin = std::min(bins - 1, int(k * rate / modelRate + 0.5));
                    const auto *share = mask + (c * bins + bin) * 4;
                    float kept = 0, total = 0;
                    for (int s = 0; s < 4; ++s) {
                        total += share[s];
                        kept += gain[s] * share[s];
                    }
                    float ratio = total > 0 ? kept / total : 1.f;
                    fft.re[k] *= ratio;
                    fft.im[k] *= ratio;
                    if (k > 0 && k < N/2) {
                        fft.re[N-k] = fft.re[k];
                        fft.im[N-k] = -fft.im[k];
                    }
                }
                fft.run(FFT_INVERSE);
                // Four quarter-hop Hann squared windows sum to 1.5.
                for (int i = 0; i < N; ++i) acc[i] += fft.re[i] * window[i] / (N * 1.5f);
            } else {
                for (int i = 0; i < N; ++i) acc[i] += x[i] * window[i] * window[i] / 1.5f;
            }
            std::copy_n(wet ? acc : x, hop, ready[c]);
            std::memmove(acc, acc + hop, (N - hop) * sizeof(float));
            std::fill_n(acc + N - hop, hop, 0.f);
            std::memmove(x, x + hop, (N - hop) * sizeof(float));
        }
        if (wet > 0) --wet;
    }
};

BCStemMixer *bc_stem_create() {
    auto *m = new (std::nothrow) BCStemMixer;
    if (m && !m->fft.setup) { delete m; return nullptr; }
    return m;
}
void bc_stem_destroy(BCStemMixer *m) { delete m; }
void bc_stem_reset(BCStemMixer *m) {
    m->filled = m->wet = m->blend = 0;
    m->priming = N;
    std::memset(m->history, 0, sizeof(m->history));
    std::memset(m->sum, 0, sizeof(m->sum));
    std::memset(m->ready, 0, sizeof(m->ready));
    std::fill_n(m->gain, 4, 1.f);
}

double bc_stem_process(BCStemMixer *m, float *left, float *right, int stride, int count,
                     double rate, double start, double secondsPerFrame,
                     const uint8_t *shares, int frames, const float *levels, bool enabled) {
    for (int i = 0; i < count; ++i) {
        if (!enabled && !m->blend) return 0;
        m->history[0][N - hop + m->filled] = left[i * stride];
        m->history[1][N - hop + m->filled] = right[i * stride];
        // A reset (including a seek) leaves N invalid output frames. Play the input
        // untouched until they have passed, then smoothly splice over one hop.
        // A missing mask still uses the same delayed timeline as separated audio.
        if (m->priming) {
            --m->priming;
        } else if (enabled && m->blend == hop) {
            left[i * stride] = m->ready[0][m->filled];
            right[i * stride] = m->ready[1][m->filled];
        } else {
            m->blend = enabled ? std::min(hop, m->blend + 1) : m->blend - 1;
            const float t = float(m->blend) / hop;
            const float weight = t * t * (3.f - 2.f * t);
            left[i * stride] += weight * (m->ready[0][m->filled] - left[i * stride]);
            right[i * stride] += weight * (m->ready[1][m->filled] - right[i * stride]);
        }
        if (++m->filled == hop) {
            m->filled = 0;
            const double centre = start + (i + 1 - N/2) * secondsPerFrame;
            const long f = std::lround(centre * modelRate / hop);
            m->frame(shares && f >= 0 && f < frames ? shares + f * 2 * bins * 4 : nullptr, rate, levels);
        }
    }
    const double t = double(m->blend) / hop;
    return N * t * t * (3 - 2 * t);
}
