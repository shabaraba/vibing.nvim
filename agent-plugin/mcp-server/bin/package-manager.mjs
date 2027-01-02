import { existsSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { join } from 'node:path';

/**
 * @typedef {object} PackageManager
 * @property {string} command
 * @property {string[]} probeArgs
 * @property {string[]} installArgs
 * @property {(outDir: string) => string[]} buildArgs
 */

/** @type {PackageManager} */
const PNPM = {
  command: 'pnpm',
  probeArgs: ['--ignore-workspace', '--version'],
  installArgs: [
    'install',
    '--frozen-lockfile',
    '--prefer-offline',
    '--reporter=silent',
    '--config.confirmModulesPurge=false',
    '--ignore-workspace',
  ],
  buildArgs: (outDir) => ['run', '--silent', '--ignore-workspace', 'build', '--outDir', outDir],
};

/** @type {PackageManager} */
const NPM = {
  command: 'npm',
  probeArgs: ['--version'],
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

/**
 * @param {PackageManager} manager
 * @param {string} mcpDir
 */
function isRunnable({ command, probeArgs }, mcpDir) {
  return spawnSync(command, probeArgs, { cwd: mcpDir, stdio: 'ignore' }).status === 0;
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
  if (isRunnable(PNPM, mcpDir)) return PNPM;
  if (wasInstalledByPnpm(mcpDir)) {
    throw new Error('node_modules was installed by pnpm, but pnpm could not be run');
  }
  return NPM;
}
