import { randomUUID } from 'crypto';
import { S3Client, GetObjectCommand, PutObjectCommand, ListObjectsV2Command } from '@aws-sdk/client-s3';
import { encrypt, decrypt } from '../crypto/envelope';
import type { MedicalRecordStore, MedicalRecord, MedicalRecordSummary, StoredRecord } from './types';

export class S3MedicalRecordStore implements MedicalRecordStore {
  private client = new S3Client({});

  constructor(private bucket: string, private prefix: string, private kmsKeyId: string) {}

  private key(id: string): string {
    return `${this.prefix}/${id}.json`;
  }

  async store(title: string, content: string): Promise<{ id: string }> {
    const id = randomUUID();
    const record: StoredRecord = {
      id,
      title,
      storedAt: new Date().toISOString(),
      content: await encrypt(content, this.kmsKeyId),
    };
    await this.client.send(
      new PutObjectCommand({
        Bucket: this.bucket,
        Key: this.key(id),
        Body: JSON.stringify(record),
        ContentType: 'application/json',
      })
    );
    return { id };
  }

  async get(id: string): Promise<MedicalRecord | null> {
    let body: string;
    try {
      const res = await this.client.send(
        new GetObjectCommand({ Bucket: this.bucket, Key: this.key(id) })
      );
      body = await res.Body!.transformToString();
    } catch (err: unknown) {
      if ((err as { name?: string }).name === 'NoSuchKey') return null;
      throw err;
    }
    const record = JSON.parse(body) as StoredRecord;
    return { ...record, content: await decrypt(record.content) };
  }

  async list(): Promise<MedicalRecordSummary[]> {
    const res = await this.client.send(
      new ListObjectsV2Command({ Bucket: this.bucket, Prefix: `${this.prefix}/` })
    );
    const keys = (res.Contents ?? []).map((o) => o.Key).filter((k): k is string => !!k);
    const records = await Promise.all(
      keys.map(async (key) => {
        const res = await this.client.send(new GetObjectCommand({ Bucket: this.bucket, Key: key }));
        const body = await res.Body!.transformToString();
        const { id, title, storedAt } = JSON.parse(body) as StoredRecord;
        return { id, title, storedAt };
      })
    );
    return records;
  }
}
