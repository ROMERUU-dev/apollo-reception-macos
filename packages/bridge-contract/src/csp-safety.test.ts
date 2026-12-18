import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';

const here = dirname(fileURLToPath(import.meta.url));
const generatedPath = resolve(here, 'generated/validators.ts');

describe('CSP safety (no unsafe-eval)', () => {
  it('runtime validation does not import the Ajv compiler', () => {
    const source = readFileSync(resolve(here, 'validation.ts'), 'utf8');
    expect(source).not.toMatch(/^import\s+Ajv\b/m);
    expect(source).not.toMatch(/\.compile\(/);
  });

  it('generated validators contain no eval, Function constructor, or require', () => {
    const generated = readFileSync(generatedPath, 'utf8');
    expect(generated).not.toMatch(/new Function|\beval\(|\bFunction\(/);
    expect(generated).not.toMatch(/\brequire\(/);
  });

  it('generated validators match the schema (run "npm run generate:validators -w @apollo/bridge-contract")', () => {
    const before = readFileSync(generatedPath, 'utf8');
    execFileSync('npx', ['tsx', resolve(here, '../scripts/generate-validators.ts')], { stdio: 'ignore' });
    expect(readFileSync(generatedPath, 'utf8')).toBe(before);
  });
});
