import { Router } from 'express';
import { requireAdmin } from '../../common/security.middleware.js';
import { requireAuth } from '../auth/supabase-auth.middleware.js';
import {
  getAdminDiagnostics,
  resetAdminCaches,
  resetAdminProviderCircuits,
} from './admin.service.js';

export const adminRouter = Router();

adminRouter.use(requireAuth, requireAdmin);

adminRouter.get('/diagnostics', async (_req, res) => {
  const diagnostics = await getAdminDiagnostics();
  res.json(diagnostics);
});

adminRouter.post('/reset-cache', (_req, res) => {
  const result = resetAdminCaches();
  res.json(result);
});

adminRouter.post('/reset-circuits', (req, res) => {
  const providerKey = req.body && typeof req.body === 'object' ? req.body.providerKey : null;
  const result = resetAdminProviderCircuits(providerKey);
  res.json(result);
});
