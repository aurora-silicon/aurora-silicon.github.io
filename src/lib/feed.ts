export interface FeedPost {
  id: string;
  data: {
    title: string;
    description: string;
    date: Date;
    authors?: string[];
    draft?: boolean;
  };
}

export const FEED_TITLE = 'Aurora Silicon Blog';
export const FEED_DESCRIPTION = 'News and development updates from Aurora Silicon.';
export const DEFAULT_SITE = 'https://aurorasilicon.org';
export const DEFAULT_AUTHOR = 'The Aurora Silicon Authors';

export function escapeXml(value: string): string {
  return value
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\uFFFE\uFFFF]/g, '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;');
}

export function publishedPosts<T extends FeedPost>(posts: readonly T[]): T[] {
  return posts
    .filter(post => !post.data.draft)
    .sort((a, b) => b.data.date.valueOf() - a.data.date.valueOf() || a.id.localeCompare(b.id));
}

function postUrl(site: URL, id: string): string {
  const encodedId = id.split('/').map(encodeURIComponent).join('/');
  return new URL(`/blog/${encodedId}/`, site).href;
}

function postAuthors(post: FeedPost): string[] {
  return post.data.authors?.length ? post.data.authors : [DEFAULT_AUTHOR];
}

export function renderRssFeed(posts: readonly FeedPost[], site: URL = new URL(DEFAULT_SITE)): string {
  const published = publishedPosts(posts);
  const blogUrl = new URL('/blog/', site).href;
  const selfUrl = new URL('/rss.xml', site).href;
  const latestDate = published[0]?.data.date;

  const items = published.map(post => {
    const url = postUrl(site, post.id);
    const creators = postAuthors(post)
      .map(author => `      <dc:creator>${escapeXml(author)}</dc:creator>`)
      .join('\n');
    return [
      '    <item>',
      `      <title>${escapeXml(post.data.title)}</title>`,
      `      <link>${escapeXml(url)}</link>`,
      `      <guid isPermaLink="true">${escapeXml(url)}</guid>`,
      `      <pubDate>${post.data.date.toUTCString()}</pubDate>`,
      creators,
      `      <description>${escapeXml(post.data.description)}</description>`,
      '    </item>',
    ].join('\n');
  });

  return [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<rss version="2.0" xmlns:atom="http://www.w3.org/2005/Atom" xmlns:dc="http://purl.org/dc/elements/1.1/">',
    '  <channel>',
    `    <title>${escapeXml(FEED_TITLE)}</title>`,
    `    <link>${escapeXml(blogUrl)}</link>`,
    `    <description>${escapeXml(FEED_DESCRIPTION)}</description>`,
    '    <language>en</language>',
    `    <atom:link href="${escapeXml(selfUrl)}" rel="self" type="application/rss+xml" />`,
    ...(latestDate ? [`    <lastBuildDate>${latestDate.toUTCString()}</lastBuildDate>`] : []),
    ...items,
    '  </channel>',
    '</rss>',
    '',
  ].join('\n');
}

export function renderAtomFeed(posts: readonly FeedPost[], site: URL = new URL(DEFAULT_SITE)): string {
  const published = publishedPosts(posts);
  const siteUrl = new URL('/', site).href;
  const blogUrl = new URL('/blog/', site).href;
  const selfUrl = new URL('/atom.xml', site).href;
  const updated = (published[0]?.data.date ?? new Date(0)).toISOString();

  const entries = published.map(post => {
    const url = postUrl(site, post.id);
    const isoDate = post.data.date.toISOString();
    const authors = postAuthors(post)
      .map(author => `    <author><name>${escapeXml(author)}</name></author>`)
      .join('\n');
    return [
      '  <entry>',
      `    <id>${escapeXml(url)}</id>`,
      `    <title>${escapeXml(post.data.title)}</title>`,
      `    <link href="${escapeXml(url)}" rel="alternate" type="text/html" />`,
      `    <published>${isoDate}</published>`,
      `    <updated>${isoDate}</updated>`,
      authors,
      `    <summary>${escapeXml(post.data.description)}</summary>`,
      '  </entry>',
    ].join('\n');
  });

  return [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<feed xmlns="http://www.w3.org/2005/Atom" xml:lang="en">',
    `  <id>${escapeXml(blogUrl)}</id>`,
    `  <title>${escapeXml(FEED_TITLE)}</title>`,
    `  <subtitle>${escapeXml(FEED_DESCRIPTION)}</subtitle>`,
    `  <updated>${updated}</updated>`,
    `  <link href="${escapeXml(selfUrl)}" rel="self" type="application/atom+xml" />`,
    `  <link href="${escapeXml(blogUrl)}" rel="alternate" type="text/html" />`,
    '  <author>',
    `    <name>${escapeXml(DEFAULT_AUTHOR)}</name>`,
    `    <uri>${escapeXml(siteUrl)}</uri>`,
    '  </author>',
    ...entries,
    '</feed>',
    '',
  ].join('\n');
}
