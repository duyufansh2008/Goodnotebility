import {readRenderSettings} from './render/preferences.mjs';

// Changing this preference reloads the document so no renderer from the old
// mode (including a shared GPU device lease or animation) can survive it.
export const plainControls=typeof window!=='undefined' && readRenderSettings().powerSaving;
