// Limits in 512 × 512 RGBA tiles (one MiB). Visible pages and the current
// encoder can pin extra surfaces until the next handoff. Keep the same
// partition in both JS realms, including Safari without deviceMemory.
const memory=(globalThis.navigator as (Navigator & {deviceMemory?:number})|undefined)?.deviceMemory;
export const cacheBudget=memory && memory<=4 ?
  {main:32,worker:16,gpu:12,pages:12} :
  {main:48,worker:24,gpu:16,pages:24};
