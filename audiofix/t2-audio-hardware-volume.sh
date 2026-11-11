#!/usr/bin/env bash
# ==============================================================================
# t2-audio-hardware-volume.sh
# Ensures the underlying Apple T2 raw speaker ALSA route remains un-attenuated
# (100% volume / 0 dB) so the PipeWire software DSP layer has full dynamic range.
# ==============================================================================
set -euo pipefail

# Wait up to 15 seconds for PipeWire and WirePlumber to initialize
for _ in {1..30}; do
    if pw-cli ls Device 2>/dev/null | grep -q 'Apple T2 Audio'; then
        break
    fi
    sleep 0.5
done

python3 - <<'EOF'
import subprocess, json, sys, time

for _ in range(15):
    try:
        out = subprocess.check_output(['pw-dump'], stderr=subprocess.DEVNULL).decode()
        data = json.loads(out)
        card = next((obj for obj in data if obj.get('info', {}).get('props', {}).get('device.nick') == 'Apple T2 Audio'), None)
        if card:
            card_id = card['id']
            routes = card.get('info', {}).get('params', {}).get('Route', [])
            speaker_route = next((r for r in routes if r.get('name') == '[Out] Speaker'), None)
            if speaker_route:
                vols = speaker_route.get('props', {}).get('channelVolumes', [])
                if vols and any(v < 0.99 for v in vols):
                    ch_count = len(vols)
                    param = {
                        'index': speaker_route['index'],
                        'device': speaker_route['device'],
                        'props': {
                            'mute': False,
                            'channelVolumes': [1.0] * ch_count
                        },
                        'save': True
                    }
                    subprocess.run(['pw-cli', 's', str(card_id), 'Route', json.dumps(param)],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
                    print(f"[t2-audio-hardware-volume] Restored raw speaker route to 1.0 (was {vols[0]:.4f})")
                sys.exit(0)
    except Exception:
        pass
    time.sleep(1)
EOF
