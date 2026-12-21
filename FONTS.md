# Fonts

| Font | Use | Licence | In git |
|---|---|---|---|
| Instrument Serif (Regular, Italic) | Large titles, onboarding headlines, greeting | SIL OFL 1.1 | Yes |
| Satoshi (variable) | All app text | ITF Free Font License | No |
| General Sans (variable) | ₹ only (Satoshi has none) | ITF Free Font License | No |
| Inter (Regular–Bold) | Fallback when Satoshi isn't present | SIL OFL 1.1 | Yes |

Satoshi and General Sans come from [Fontshare](https://www.fontshare.com). Their licence allows use in apps but not handing the files to others, so they stay out of this public repo (see `.gitignore`).

To build with them, download both from Fontshare and copy the variable TTFs:

- iOS: `Tula/Fonts/Satoshi-Variable.ttf`, `Tula/Fonts/GeneralSans-Variable.ttf`
- Android: `core/designsystem/src/main/assets/fonts/Satoshi-Variable.ttf`, `core/designsystem/src/main/assets/fonts/GeneralSans-Variable.ttf`

Don't modify them (the licence forbids it). Without them the apps fall back to Inter.
