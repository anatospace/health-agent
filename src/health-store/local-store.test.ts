import { describe, it, expect, vi, afterEach } from 'vitest';
import { mkdtemp, rm } from 'fs/promises';
import { tmpdir } from 'os';
import { join } from 'path';

vi.mock('../crypto/envelope', () => ({
  encrypt: async (content: string) => ({
    ciphertext: Buffer.from(content, 'utf-8').toString('base64'),
    iv: '',
    authTag: '',
    encryptedDataKey: '',
    keyId: 'fake-key',
  }),
  decrypt: async (blob: { ciphertext: string }) => Buffer.from(blob.ciphertext, 'base64').toString('utf-8'),
}));

const { LocalMedicalRecordStore } = await import('./local-store');

let dirs: string[] = [];

async function makeStore() {
  const dir = await mkdtemp(join(tmpdir(), 'health-store-test-'));
  dirs.push(dir);
  return new LocalMedicalRecordStore(dir, 'fake-key');
}

afterEach(async () => {
  await Promise.all(dirs.map((d) => rm(d, { recursive: true, force: true })));
  dirs = [];
});

describe('LocalMedicalRecordStore', () => {
  it('stores and retrieves a record round-trip', async () => {
    const store = await makeStore();
    const { id } = await store.store('Allergy note', 'Allergic to penicillin');
    const record = await store.get(id);
    expect(record).not.toBeNull();
    expect(record?.title).toBe('Allergy note');
    expect(record?.content).toBe('Allergic to penicillin');
  });

  it('returns null for an unknown id', async () => {
    const store = await makeStore();
    expect(await store.get('does-not-exist')).toBeNull();
  });

  it('lists summaries without content, for all stored records', async () => {
    const store = await makeStore();
    await store.store('First', 'first content');
    await store.store('Second', 'second content');
    const summaries = await store.list();
    expect(summaries).toHaveLength(2);
    expect(summaries.map((s) => s.title).sort()).toEqual(['First', 'Second']);
    expect(summaries[0]).not.toHaveProperty('content');
  });

  it('returns an empty list when the store directory does not exist yet', async () => {
    const dir = join(tmpdir(), 'health-store-test-nonexistent-' + Math.random());
    const store = new LocalMedicalRecordStore(dir, 'fake-key');
    expect(await store.list()).toEqual([]);
  });
});
