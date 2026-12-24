# iPhone Widget (Scriptable)

Native iOS Home Screen (Medium 4×2, Small 2×2) and Lock Screen (Circular &
Rectangular) widgets powered by [Scriptable](https://scriptable.app/) (free, no
ads, no subscriptions).

## Scriptable Loader

Paste this once into a new Scriptable script on each iPhone so future edits to
`water-tank.js` on `mhrLab` update automatically:

```javascript
const URL = "https://mhrlab.tail9844e6.ts.net/iphone/water-tank.js";
const fm = FileManager.local();
const cache = fm.joinPath(fm.cacheDirectory(), "water-tank-remote.js");
let code = null;
try {
  const req = new Request(URL);
  req.timeoutInterval = 6;
  code = await req.loadString();
  fm.writeString(cache, code);
} catch (_) {
  if (fm.fileExists(cache)) code = fm.readString(cache);
}
if (code) await (new Function("return (async () => {" + code + "\n})()"))();
```

## Regenerating the Background Plates

`bake_plates.py` pre-renders the 6 Retina Day/Golden/Night plates into
`../tank-hub/assets/` using Pillow:

```bash
python bake_plates.py
```
