# iPhone Widget (Scriptable)

Native iOS Home Screen (Medium 4×2, Small 2×2) and Lock Screen (Circular &
Rectangular) widgets powered by [Scriptable](https://scriptable.app/) (free, no
ads, no subscriptions).

## Quick Setup on iPhone (~2 minutes)

1. Install **Scriptable** from the App Store.
2. On the iPhone, open `https://tank.mhr.olek.co.nz/iphone/water-tank.js` in
   Safari (or AirDrop `water-tank.js` directly), select all & copy.
3. Open **Scriptable** → tap **+** → paste → tap the title at top and rename it
   to **Water Tank** → tap **▶** (Play) once to verify the preview loads and
   caches the background plates.
4. Go to the iPhone **Home Screen** → long-press empty space → **+** → search
   **Scriptable** → pick **Medium** (or **Small**) → **Add Widget**.
5. Long-press the new widget → **Edit Widget**:
   - **Script**: `Water Tank`
   - **When Interacting**: `Open URL` → `https://tank.mhr.olek.co.nz`
   - **Parameter** *(optional)*: leave blank to use `https://tank.mhr.olek.co.nz`,
     or enter `http://192.168.0.200:8085` for LAN/Tailscale-only.

## Regenerating the Background Plates

`bake_plates.py` pre-renders the 6 Retina Day/Golden/Night plates into
`../tank-hub/assets/` using Pillow:

```bash
python bake_plates.py
```
