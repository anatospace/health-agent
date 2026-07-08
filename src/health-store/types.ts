import type { EncryptedBlob } from '../crypto/envelope';

export interface MedicalRecordSummary {
  id: string;
  title: string;
  storedAt: string;
}

export interface MedicalRecord extends MedicalRecordSummary {
  content: string;
}

export interface StoredRecord extends MedicalRecordSummary {
  content: EncryptedBlob;
}

export interface MedicalRecordStore {
  store(title: string, content: string): Promise<{ id: string }>;
  get(id: string): Promise<MedicalRecord | null>;
  list(): Promise<MedicalRecordSummary[]>;
}
