import type { APIRoute } from 'astro';
import { getCollection } from 'astro:content';
import { DEFAULT_SITE, renderAtomFeed } from '../lib/feed';

export const GET: APIRoute = async ({ site }) => {
  const posts = await getCollection('blog');
  const xml = renderAtomFeed(posts, site ?? new URL(DEFAULT_SITE));
  return new Response(xml, {
    headers: {
      'Content-Type': 'application/atom+xml; charset=utf-8',
    },
  });
};
