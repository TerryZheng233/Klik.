// node website/build.mjs → website/dist/index.html. No dependencies or server.
import { copyFileSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const root = new URL('./',import.meta.url);
const load = path => readFileSync(new URL(path, root), 'utf8');
const mime = {woff2:'font/woff2', png:'image/png', webp:'image/webp'};
const files = new Set(['styles.css']);
function embed(path) {
  const type = mime[path.split('.').pop()];
  if (!type || !/^assets\/[\w.-]+$/.test(path)) throw Error('Unexpected asset ' + path);
  files.add(path);
  return 'data:' + type + ';base64,' + readFileSync(new URL(path, root)).toString('base64');
}
const css = load('styles.css').replace(/url\((assets\/[^)]+)\)/g, (_,path) => 'url(' + embed(path) + ')');
const scripts = [];
const source = load('index.html');
const html = source
  .replace(/^\s*<meta property="og:image".*?>/m, '')
  .replace(/<link rel="stylesheet" href="styles.css">/, () => '<style>\n' + css + '\n</style>')
  .replace(/\s*<script src="([\w.-]+\.js)" defer><\/script>/g, (_,file) => {
    files.add(file);
    scripts.push('<script>\n' + load(file).replace(/<\/script>/gi, '<\\/script>') + '\n</script>');
    return '';
  })
  .replace(/(src|href)="(assets\/[^"]+)"/g, (_,attr,path) => attr + '="' + embed(path) + '"');

const licences = readdirSync(new URL('assets/', root))
  .filter(name => name.endsWith('.txt')).sort()
  .map(name => {
    files.add('assets/'+name);
    return name + '\n' + load('assets/'+name);
  });
licences.unshift(load('../LICENSE'));
const notice = '<script id="notices" type="text/plain">\n' + licences.join('\n\n') + '\n</script>';
const page = html.replace('</body>', () => scripts.join('\n') + '\n' + notice + '\n</body>');
if (scripts.length !== 2 || /(?:src|href)="assets\/|url\(assets\//.test(page)) throw Error('Incomplete standalone page');
mkdirSync(new URL('dist/', root), {recursive:true});
const out = new URL('dist/index.html', root);
writeFileSync(out, page);
console.log(fileURLToPath(out), Buffer.byteLength(page), 'bytes');

// On Pages, keep images and fonts separate so they can be lazy-loaded and cached.
// Only ship the public files referenced above, even in a full repository checkout.
if (process.argv[2] === '--pages') {
  const base = new URL(process.argv[3]);
  if (base.protocol !== 'https:' || base.search || base.hash) throw Error('Expected an HTTPS site URL');
  if (!base.pathname.endsWith('/')) base.pathname += '/';
  const site = new URL('_site/',root);
  mkdirSync(new URL('assets/',site), {recursive:true});
  for (const file of files) copyFileSync(new URL(file,root),new URL(file,site));
  copyFileSync(new URL('../LICENSE',root),new URL('LICENSE.txt',site));
  const publicHTML = source.replace(/<meta property="og:image" content="([^"]+)">/, (_,path) => {
    if (!files.has(path)) throw Error('Missing social image ' + path);
    return [
      '<link rel="canonical" href="' + base.href + '">',
      '<meta property="og:url" content="' + base.href + '">',
      '<meta property="og:type" content="website">',
      '<meta property="og:image" content="' + new URL(path,base).href + '">',
      '<meta name="twitter:card" content="summary_large_image">'
    ].join('\n  ');
  });
  writeFileSync(new URL('index.html',site),publicHTML);
  console.log(fileURLToPath(site), 'ready for', base.href);
}
