import {readRenderSettings} from '../render/preferences.mjs';

// One control set for the lifetime of this document. Like the paper renderer,
// changing this preference reloads settings to release the old GPU contexts.
export const powerSaving=readRenderSettings().powerSaving;
