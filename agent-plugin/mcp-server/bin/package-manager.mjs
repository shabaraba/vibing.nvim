import { existsSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { join } from 'node:path';

/**
 * @typedef {object} PackageManager
 * @property {string} command
 * @property {string[]} installArgs
 * @property {(outDir: string) => string[]} buildArgs
 */

/** @type {PackageManager} */
const PNPM = {
  command: 'pnpm',
  installArgs: [
    'install',
    '--frozen-lockfile',
    '--prefer-offline',
    '--reporter=silent',
    '--config.confirmModulesPurge=false',
  ],
  buildArgs: (outDir) => ['run', '--silent', 'build', '--outDir', outDir],
};

/** @type {PackageManager} */
const NPM = {
  command: 'npm',
  installArgs: [
    'install',
    '--no-package-lock',
    '--prefer-offline',
    '--no-audit',
    '--no-fund',
    '--silent',
  ],
  buildArgs: (outDir) => ['run', 'build', '--silent', '--', '--outDir', outDir],
};

/** @param {string} command */
function isRunnable(command) {
  return spawnSync(command, ['--version'], { stdio: 'ignore' }).status === 0;
}

/** @param {string} mcpDir */
function wasInstalledByPnpm(mcpDir) {
  return existsSync(join(mcpDir, 'node_modules', '.pnpm'));
}

/**
 * @param {string} mcpDir
 * @returns {PackageManager}
 */
export function choosePackageManager(mcpDir) {
  if (isRunnable(PNPM.command)) return PNPM;
  if (wasInstalledByPnpm(mcpDir)) {
    throw new Error('node_modules was installed by pnpm, but pnpm is not on PATH');
  }
  return NPM;
}
