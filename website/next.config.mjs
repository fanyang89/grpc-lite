import { createMDX } from 'fumadocs-mdx/next';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const withMDX = createMDX();

const localIPv4s = Object.values(os.networkInterfaces())
  .flat()
  .filter((iface) => iface && iface.family === 'IPv4' && !iface.internal)
  .map((iface) => iface.address);

const extraOrigins = (process.env.ALLOWED_DEV_ORIGINS ?? '')
  .split(',')
  .map((s) => s.trim())
  .filter(Boolean);

const allowedDevOrigins = Array.from(new Set([...localIPv4s, ...extraOrigins]));

export default withMDX({
  output: 'export',
  basePath: '/grpc-lite',
  trailingSlash: true,
  images: { unoptimized: true },
  allowedDevOrigins,
  turbopack: { root: path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..') },
});
