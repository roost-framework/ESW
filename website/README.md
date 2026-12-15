# ESW website

The public site at **https://roost-framework.github.io/ESW/**. Plain HTML
and CSS with a small progressive-enhancement script; no build step.

Preview locally:

```sh
python3 -m http.server --directory website 8000
```

Check before pushing:

```sh
node --check website/script.js
python3 website/check.py
```

Pushing changes under `website/` to `main` deploys the site through
`.github/workflows/pages.yml`.

- The look follows the Roost site (`roost-framework/swift-roost`, `website/`).
  Shared tokens and components (`style.css`, `script.js`, `assets/theme.js`)
  are copied by hand, not linked; keep them in step with that site.
- Keep version numbers in the hero badge, install command and footer aligned
  with releases.
- Code samples must compile against the latest release tag. Reproduce them in
  `Fixtures/PluginConsumer` (file templates, typed views, components) or a test
  target (`#live` views), build, then delete the scratch files.
