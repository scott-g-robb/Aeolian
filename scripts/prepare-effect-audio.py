#!/usr/bin/env python3
"""Prepare maintainer-supplied recordings. No network or recording access."""
import array, hashlib, json, math, random, subprocess, sys, wave
from pathlib import Path

source=Path(sys.argv[1]); root=Path(__file__).resolve().parent.parent
output=root/'Resources/Sounds'; output.mkdir(parents=True,exist_ok=True)
ffmpeg='/opt/homebrew/bin/ffmpeg'
alignment={}
def convert(name,destination,start=None,end=None):
    command=[ffmpeg,'-hide_banner','-loglevel','error','-y','-i',str(source/name)]
    if start is not None: command += ['-ss',str(start),'-t',str(end-start)]
    flight=destination.startswith('FireworkFlight')
    filters='highpass=f=35,'+('lowpass=f=2400,' if flight else '')+f'loudnorm=I=-23:TP=-3:LRA=11,afade=t=in:d={0.025 if flight else 0.003},areverse,afade=t=in:d=0.018,areverse'
    command += ['-af',filters,
                '-ar','44100','-ac','2','-c:a','pcm_s16le',str(output/destination)]
    subprocess.run(command,check=True)
    # Match short droplet peaks; LUFS alone is unreliable on isolated sub-second
    # transients. Leave 6 dB headroom on every supplied recording after resampling.
    path=output/destination
    with wave.open(str(path),'rb') as f: params=f.getparams();samples=array.array('h',f.readframes(f.getnframes()))
    peak=max(abs(v) for v in samples)/32768
    gain=(0.45/peak) if destination.startswith('Drop') else min(1,0.50/max(peak,0.00001))
    samples=array.array('h',(int(max(-32767,min(32767,v*gain))) for v in samples))
    if destination.startswith('Drop') or Path(destination).stem in ['ThunderClap','SmallThunderClap','SingleFireworkBoom','FireworkCluster']:
        mono=[max(abs(samples[i]),abs(samples[i+1])) for i in range(0,len(samples),2)]
        peak=mono.index(max(mono));start=max(0,peak-int(44100*.003));samples=samples[start*2:]
        for i in range(min(44,len(samples)//2)):
            for c in range(2):samples[2*i+c]=int(samples[2*i+c]*i/44)
        alignment[Path(destination).stem]={'removedLeadSeconds':start/44100,'peakSeconds':(peak-start)/44100}
    with wave.open(str(path),'wb') as f:f.setparams(params);f.writeframes(samples.tobytes())

# Separate hits and their natural tails; never replay the ten-second sequence.
cuts=[(.48,.88),(.95,1.40),(1.68,2.12),(2.40,2.98),(3.18,3.76),(4.33,4.88),
      (5.30,5.86),(6.12,6.72),(6.91,7.50),(7.95,8.56),(9.04,9.65)]
for i,(start,end) in enumerate(cuts): convert('WaterDroplets.mp3',f'Drop{i+1:02}.wav',start,end)
for name in ['FireworkFlight','FireworkFlight2','FireworkCluster','SingleFireworkBoom','Thunder','ThunderClap','SmallThunderClap']:
    convert(name+'.mp3',name+'.wav')

for name in ['RainBed1.wav','RainBed2.wav']:(output/name).unlink(missing_ok=True)
manifest={'dropletCuts':cuts,'transientAlignment':alignment,'sourceHashes':{p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in source.glob('*.mp3')}}
(output/'manifest.json').write_text(json.dumps(manifest,indent=2)+'\n')
print(f'Prepared {len(list(output.glob("*.wav")))} sound assets in {output}')
