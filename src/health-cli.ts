import { appendFile, mkdir } from 'fs/promises';
import { dirname } from 'path';
import { LocalMedicalRecordStore } from './health-store/local-store';
import { S3MedicalRecordStore } from './health-store/s3-store';
import type { MedicalRecordStore } from './health-store/types';

const DATA_DIR = process.env.DATA_DIR ?? '/app/data';
const FORUM_LOG_PATH = `${DATA_DIR}/forum-posts.jsonl`;

function getStore(): MedicalRecordStore {
  const bucket = process.env.STATE_BUCKET;
  const kmsKeyId = process.env.MEDICAL_RECORDS_KMS_KEY_ID;
  if (!kmsKeyId) {
    throw new Error('MEDICAL_RECORDS_KMS_KEY_ID is required');
  }
  return bucket
    ? new S3MedicalRecordStore(bucket, 'medical-records', kmsKeyId)
    : new LocalMedicalRecordStore(`${DATA_DIR}/medical-records`, kmsKeyId);
}

async function run(argv: string[]): Promise<void> {
  const [command, ...args] = argv;
  const store = getStore();

  switch (command) {
    case 'store': {
      const [title, content] = args;
      if (!title || !content) throw new Error('usage: store <title> <content>');
      const { id } = await store.store(title, content);
      console.log(JSON.stringify({ id }));
      break;
    }
    case 'get': {
      const [id] = args;
      if (!id) throw new Error('usage: get <id>');
      const record = await store.get(id);
      console.log(JSON.stringify(record));
      break;
    }
    case 'list': {
      const records = await store.list();
      console.log(JSON.stringify(records));
      break;
    }
    case 'post-stub': {
      const [text] = args;
      if (!text) throw new Error('usage: post-stub <text>');
      await mkdir(dirname(FORUM_LOG_PATH), { recursive: true });
      const entry = { timestamp: new Date().toISOString(), questionText: text, status: 'stubbed-not-posted' };
      await appendFile(FORUM_LOG_PATH, JSON.stringify(entry) + '\n', 'utf-8');
      console.log(JSON.stringify(entry));
      break;
    }
    default:
      throw new Error(`unknown command: ${command}. expected one of: store, get, list, post-stub`);
  }
}

if (require.main === module) {
  run(process.argv.slice(2)).catch((err) => {
    console.error(err.message ?? err);
    process.exit(1);
  });
}
