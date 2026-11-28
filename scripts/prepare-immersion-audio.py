#!/usr/bin/env python3
"""Prepare the additional, maintainer-supplied rain/water/firework recordings."""
import array, hashlib, json, math, shutil, subprocess, sys, tempfile, wave
from pathlib import Path

source = Path(sys.argv[1])
output = Path(__file__).resolve().parent.parent / 'Resources/Sounds'
ffmpeg = shutil.which('ffmpeg') or '/opt/homebrew/bin/ffmpeg'
inputs = {
    'WetConcreteRain': 'wet_concrete_rain_texture (1).wav',
    'WetConcreteDrop': 'wet_concrete_drop.wav',
    'WaterSplash': 'WaterSplash.mp3',
    'LowFireworkBoom': 'LowFireworkBoom.mp3',
    'HighFireworkBoom': 'HighFireworkBoom.mp3',
}
report = {}
with tempfile.TemporaryDirectory() as temporary:
    for name, filename in inputs.items():
        original = source / filename
        if not original.exists() and name == 'WetConcreteRain':
            original = source / 'wet_concrete_rain_texture.wav'
        temporary_file = Path(temporary) / (name + '.wav')
        ambient = name == 'WetConcreteRain'
        subprocess.run([ffmpeg, '-hide_banner', '-loglevel', 'error', '-y', '-i', str(original),
                        '-af', f'highpass=f={45 if name == "WetConcreteDrop" else 35},loudnorm=I={-25 if ambient else -23}:TP=-6:LRA=11',
                        '-ar', '44100', '-ac', '2', '-c:a', 'pcm_s16le', str(temporary_file)], check=True)
        with wave.open(str(temporary_file), 'rb') as audio:
            params = audio.getparams()
            samples = array.array('h', audio.readframes(audio.getnframes()))
        if ambient:
            frames = len(samples) // 2
            overlap = int(44100 * 0.12)
            join = array.array('h')
            for i in range(overlap):
                a = math.cos(i / overlap * math.pi / 2)
                b = math.sin(i / overlap * math.pi / 2)
                for channel in range(2):
                    value = samples[2 * (frames - overlap + i) + channel] * a + samples[2 * i + channel] * b
                    join.append(int(max(-16000, min(16000, value))))
            samples = samples[overlap * 2:(frames - overlap) * 2] + join
            metadata = {'equalPowerCrossfadeSeconds': 0.12,
                        'seamDelta': max(abs(samples[c] - samples[-2+c]) for c in range(2)) / 32768}
        else:
            peak = max(abs(v) for v in samples)
            gain = min(1, 16383 / max(1, peak))
            samples = array.array('h', (int(v * gain) for v in samples))
            levels = [max(abs(samples[i]), abs(samples[i+1])) for i in range(0, len(samples), 2)]
            peak_at = levels.index(max(levels))
            lead = max(0, peak_at - int(44100 * 0.003))
            samples = samples[lead * 2:]
            for i in range(min(44, len(samples) // 2)):
                for channel in range(2):
                    samples[2*i+channel] = int(samples[2*i+channel] * i / 44)
            metadata = {'peakSeconds': (peak_at - lead) / 44100,
                        'samplePeak': max(abs(v) for v in samples) / 32768}
        with wave.open(str(output / (name + '.wav')), 'wb') as audio:
            audio.setparams(params)
            audio.writeframes(samples.tobytes())
        report[name] = dict(metadata, source=original.name,
                            sourceSHA256=hashlib.sha256(original.read_bytes()).hexdigest())
(output / 'immersion-manifest.json').write_text(json.dumps(report, indent=2) + '\n')
print('Prepared five additional sound assets.')
