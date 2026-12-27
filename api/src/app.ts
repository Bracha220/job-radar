import express from 'express';
import { pool } from './db.js';

export function createApp() {
  const app = express();
  app.use(express.json());

  // Health check: confirms the API is up, the database answers, and pgvector is installed.
  app.get('/health', async (_req, res) => {
    try {
      const { rows } = await pool.query<{ pgvector: boolean }>(
        "SELECT EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'vector') AS pgvector",
      );
      res.json({ status: 'ok', db: true, pgvector: rows[0].pgvector });
    } catch (err) {
      console.error('Health check failed:', err);
      res.status(503).json({ status: 'error', db: false });
    }
  });

  return app;
}
