import { randomUUID } from 'crypto';
import { readFile, writeFile, mkdir, readdir } from 'fs/promises';
import { join } from 'path';
import { encrypt, decrypt } from '../crypto/envelope';
import type { MedicalRecordStore, MedicalRecord, MedicalRecordSummary, StoredRecord } from './types';

export class LocalMedicalRecordStore implements MedicalRecordStore {
  constructor(private dir: string, private kmsKeyId: string) {}

  async store(title: string, content: string): Promise<{ id: string }> {
    const id = randomUUID();
    const record: StoredRecord = {
      id,
      title,
      storedAt: new Date().toISOString(),
      content: await encrypt(content, this.kmsKeyId),
    };
    await mkdir(this.dir, { recursive: true });
    await writeFile(join(this.dir, `${id}.json`), JSON.stringify(record), 'utf-8');
    return { id };
  }

  async get(id: string): Promise<MedicalRecord | null> {
    let body: string;
    try {
      body = await readFile(join(this.dir, `${id}.json`), 'utf-8');
    } catch (err: unknown) {
      if ((err as NodeJS.ErrnoException).code === 'ENOENT') return null;
      throw err;
    }
    const record = JSON.parse(body) as StoredRecord;
    return { ...record, content: await decrypt(record.content) };
  }

  async list(): Promise<MedicalRecordSummary[]> {
    let files: string[];
    try {
      files = await readdir(this.dir);
    } catch (err: unknown) {
      if ((err as NodeJS.ErrnoException).code === 'ENOENT') return [];
      throw err;
    }
    const records = await Promise.all(
      files
        .filter((f) => f.endsWith('.json'))
        .map(async (f) => {
          const body = await readFile(join(this.dir, f), 'utf-8');
          const { id, title, storedAt } = JSON.parse(body) as StoredRecord;
          return { id, title, storedAt };
        })
    );
    return records;
  }
}
