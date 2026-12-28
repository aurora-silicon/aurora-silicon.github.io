import type { APIRoute } from 'astro';
import { getCollection } from 'astro:content';
import { DEFAULT_SITE, renderRssFeed } from '../lib/feed';

export const GET: APIRoute = async ({ site }) => {
  const posts = await getCollection('blog');
  const xml = renderRssFeed(posts, site ?? new URL(DEFAULT_SITE));
  return new Response(xml, {
    headers: {
      'Content-Type': 'application/rss+xml; charset=utf-8',
    },
  });
};
