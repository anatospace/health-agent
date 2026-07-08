import { describe, it, expect, vi } from 'vitest';

const fixedDataKey = Buffer.alloc(32, 7);

vi.mock('@aws-sdk/client-kms', () => {
  class GenerateDataKeyCommand {
    input: unknown;
    constructor(input: unknown) {
      this.input = input;
    }
  }
  class DecryptCommand {
    input: unknown;
    constructor(input: unknown) {
      this.input = input;
    }
  }
  class KMSClient {
    async send(command: unknown) {
      if (command instanceof GenerateDataKeyCommand) {
        return { Plaintext: fixedDataKey, CiphertextBlob: Buffer.from('fake-encrypted-data-key') };
      }
      if (command instanceof DecryptCommand) {
        return { Plaintext: fixedDataKey };
      }
      throw new Error('unexpected KMS command');
    }
  }
  return { KMSClient, GenerateDataKeyCommand, DecryptCommand };
});

const { encrypt, decrypt } = await import('./envelope');

describe('envelope encryption', () => {
  it('round-trips plaintext through encrypt/decrypt', async () => {
    const blob = await encrypt('hello world', 'test-key-id');
    expect(await decrypt(blob)).toBe('hello world');
  });

  it('fails to decrypt when the auth tag has been tampered with', async () => {
    const blob = await encrypt('hello world', 'test-key-id');
    const tampered = { ...blob, authTag: Buffer.alloc(16, 1).toString('base64') };
    await expect(decrypt(tampered)).rejects.toThrow();
  });

  it('fails to decrypt when the ciphertext has been tampered with', async () => {
    const blob = await encrypt('hello world', 'test-key-id');
    const tampered = { ...blob, ciphertext: Buffer.from('not the real ciphertext').toString('base64') };
    await expect(decrypt(tampered)).rejects.toThrow();
  });
});
