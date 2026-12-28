#import "MGLevels.h"
#import <Accelerate/Accelerate.h>

@implementation MGLevels {
    vDSP_DFT_Setup _dft;
    float _window[MGLevelSamples], _bars[MGLevelBars], _caps[MGLevelBars];
    double _rest[MGLevelBars];   // how long a line still stays where it is
    double _loud, _heard;        // the level that stands at 72 %, and for how long there has been sound
}

- (instancetype)init {
    if ((self = [super init])) {
        _dft = vDSP_DFT_zop_CreateSetup(NULL, MGLevelSamples, vDSP_DFT_FORWARD);
        vDSP_hann_window(_window, MGLevelSamples, vDSP_HANN_DENORM);
        _loud = -30;
    }
    return self;
}
- (void)dealloc { if (_dft) vDSP_DFT_DestroySetup(_dft); }
- (const float *)bars { return _bars; }
- (const float *)caps { return _caps; }

/// The strongest frequency of every band from 40 Hz to 16 kHz in dB. Music has less energy the higher it gets, hence 3.5 dB more per octave.
- (void)bands:(double *)db of:(const float *)samples rate:(double)rate {
    static const float zero[MGLevelSamples];
    float in[MGLevelSamples], re[MGLevelSamples], im[MGLevelSamples];
    vDSP_vmul(samples, 1, _window, 1, in, 1, MGLevelSamples);
    vDSP_DFT_Execute(_dft, in, zero, re, im);
    double bin = rate / MGLevelSamples;
    for (int b = 0; b < MGLevelBars; b++) {
        double low = 40 * pow(400, (double)b / MGLevelBars), high = 40 * pow(400, (b + 1.0) / MGLevelBars);
        int from = MAX(1, (int)(low / bin)), to = MIN(MGLevelSamples / 2, MAX(from + 1, (int)(high / bin)));
        float peak = 0;
        for (int i = from; i < to; i++) peak = MAX(peak, re[i] * re[i] + im[i] * im[i]);
        db[b] = 10 * log10(peak / ((double)MGLevelSamples * MGLevelSamples / 16) + 1e-12) + 3.5 * log2(sqrt(low * high) / 1000);
    }
}

static int Louder(const void *a, const void *b) { double x = *(const double *)a, y = *(const double *)b; return (x < y) - (x > y); }

- (void)take:(const float *)samples rate:(double)rate after:(double)seconds {
    double db[MGLevelBars], sorted[MGLevelBars], loud = 0;
    if (samples) [self bands:db of:samples rate:rate > 0 ? rate : 44100];
    else for (int b = 0; b < MGLevelBars; b++) db[b] = -120;
    memcpy(sorted, db, sizeof db);
    qsort(sorted, MGLevelBars, sizeof *sorted, Louder);
    for (int i = 0; i < MGLevelBars / 4; i++) loud += sorted[i] / (MGLevelBars / 4);
    loud = MAX(loud, sorted[0] - 8);
    if (loud > -84) {   // a pause does not make the noise in it loud
        loud = MIN(-14, MAX(-66, loud));
        _loud += (loud - _loud) * (1 - exp(-seconds / (_heard < 1 ? 0.3 : loud > _loud ? 1.5 : 5)));
        _heard += seconds;
    }
    for (int b = 0; b < MGLevelBars; b++) {
        double height = 0.72 + (db[b] - _loud) / 48;
        if (height > 0.85) height = 0.85 + 0.15 * (1 - exp((0.85 - height) / 0.15));   // never flat against the top
        height = MAX(0, height);
        _bars[b] += (height - _bars[b]) * (1 - exp(-seconds / (height > _bars[b] ? 0.045 : 0.22)));
        if (_bars[b] >= _caps[b]) { _caps[b] = _bars[b]; _rest[b] = 0.6; }
        else if ((_rest[b] -= seconds) <= 0) _caps[b] = MAX(_bars[b], _caps[b] - 0.7 * seconds);
    }
}
@end
