import path from 'node:path';
import dotenv from 'dotenv';
import { z } from 'zod';

// The .env file lives in the repo root; the API is started from the api/ folder.
dotenv.config({ path: path.resolve(process.cwd(), '../.env') });

const schema = z.object({
  POSTGRES_USER: z.string().default('jobradar'),
  POSTGRES_PASSWORD: z.string().min(1, 'POSTGRES_PASSWORD is required'),
  POSTGRES_DB: z.string().default('jobradar'),
  POSTGRES_HOST: z.string().default('localhost'),
  POSTGRES_PORT: z.coerce.number().default(5432),
  API_PORT: z.coerce.number().default(3000),
});

const parsed = schema.safeParse(process.env);
if (!parsed.success) {
  console.error('Invalid environment configuration:', parsed.error.flatten().fieldErrors);
  process.exit(1);
}

export const config = parsed.data;
