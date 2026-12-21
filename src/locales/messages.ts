import type {MessageTable} from '../../shared/language.ts';
import common from './messages/common.ts';
import voice from './messages/voice.ts';
import search from './messages/search.ts';
import sync from './messages/sync.ts';
import settings from './messages/settings.ts';
import tutorial from './messages/tutorial.ts';
import assistant from './messages/assistant.ts';
import documents from './messages/documents.ts';
import canvas from './messages/canvas.ts';
import boards from './messages/boards.ts';
import tutor from '../../shared/assistant-messages.ts';

// The same lookup table is used by the window and its workers. Tests reject
// duplicate keys between features before a new catalog is shipped.
export const messages: MessageTable = {
  ...common, ...voice, ...search, ...sync, ...settings, ...tutorial, ...assistant, ...documents, ...canvas, ...boards, ...tutor
};
