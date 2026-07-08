import { randomBytes, createCipheriv, createDecipheriv } from 'crypto';
import { KMSClient, GenerateDataKeyCommand, DecryptCommand } from '@aws-sdk/client-kms';

export interface EncryptedBlob {
  ciphertext: string; // base64
  iv: string; // base64, 12 bytes
  authTag: string; // base64, 16 bytes
  encryptedDataKey: string; // base64, KMS CiphertextBlob
  keyId: string;
}

const client = new KMSClient({});

export async function encrypt(plaintext: string, keyId: string): Promise<EncryptedBlob> {
  const { Plaintext, CiphertextBlob } = await client.send(
    new GenerateDataKeyCommand({ KeyId: keyId, KeySpec: 'AES_256' })
  );
  const dataKey = Buffer.from(Plaintext as Uint8Array);
  const iv = randomBytes(12);
  const cipher = createCipheriv('aes-256-gcm', dataKey, iv);
  const ciphertext = Buffer.concat([cipher.update(plaintext, 'utf-8'), cipher.final()]);
  dataKey.fill(0);

  return {
    ciphertext: ciphertext.toString('base64'),
    iv: iv.toString('base64'),
    authTag: cipher.getAuthTag().toString('base64'),
    encryptedDataKey: Buffer.from(CiphertextBlob as Uint8Array).toString('base64'),
    keyId,
  };
}

export async function decrypt(blob: EncryptedBlob): Promise<string> {
  const { Plaintext } = await client.send(
    new DecryptCommand({ CiphertextBlob: Buffer.from(blob.encryptedDataKey, 'base64') })
  );
  const dataKey = Buffer.from(Plaintext as Uint8Array);
  const decipher = createDecipheriv('aes-256-gcm', dataKey, Buffer.from(blob.iv, 'base64'));
  decipher.setAuthTag(Buffer.from(blob.authTag, 'base64'));
  const plaintext = Buffer.concat([
    decipher.update(Buffer.from(blob.ciphertext, 'base64')),
    decipher.final(),
  ]);
  dataKey.fill(0);
  return plaintext.toString('utf-8');
}
