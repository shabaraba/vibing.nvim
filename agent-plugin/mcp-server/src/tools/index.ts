import { bufferTools } from './buffer.js';
import { cursorTools } from './cursor.js';
import { windowTools } from './window.js';
import { lspTools } from './lsp.js';
import { executeTools } from './execute.js';
import { instanceTools } from './instances.js';
import { chatTools } from './chat.js';
import { highlightTools } from './highlight.js';
import { annotationTools } from './annotations.js';
import { qflistTools } from './qflist.js';
import { dapTools } from './dap.js';
import { jobTools } from './jobs.js';
import { sessionTools } from './sessions.js';
import { permissionTools } from './permission.js';
import { promptTools } from './prompts.js';
import { pileTools } from './pile.js';
import { projectTools } from './project.js';

export const allTools = [
  ...bufferTools,
  ...cursorTools,
  ...windowTools,
  ...lspTools,
  ...executeTools,
  ...instanceTools,
  ...chatTools,
  ...highlightTools,
  ...annotationTools,
  ...qflistTools,
  ...dapTools,
  ...jobTools,
  ...sessionTools,
  ...permissionTools,
  ...promptTools,
  ...pileTools,
  ...projectTools,
];
