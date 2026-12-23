# Liquid Glass UI (MIT)

Source: https://github.com/bilalgursen/liquid-glass/tree/eb79ea775ff7f099145a2731c4468dc756337fbf/src/components/liquid-glass

`FangxiaAppearance` ports the surface/track/frost colors from `controls/glass/tokens.ts`,
the spring coefficients and damped response from `engine.ts` and `controls/glass/physics.ts`,
and the traveling lens proportions from `glass-lens.tsx`. The native implementation
uses SwiftUI and Core Animation for interpolation, with smaller displacements on compact
Mac controls. The React components, WebGL renderer and UI SDK aren't bundled.
