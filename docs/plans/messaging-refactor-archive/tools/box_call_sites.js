// Counts calls from the MessagingProvider library into box objects held in its public fields.
// Usage: node box_call_sites.js <repo-root>
const fs=require('fs'),path=require('path');
const root=process.argv[2]||'.';const lib=path.join(root,'frontend/lib/providers');
const files=[path.join(lib,'messaging_provider.dart'),...fs.readdirSync(path.join(lib,'messaging')).filter(f=>f.endsWith('.dart')).map(f=>path.join(lib,'messaging',f))];
const FIELDS=['boxOutbox','boxSiblings','boxFriends','boxFirstContact','boxMedia','boxAlive','profilePhotos'];
const cnt=new Map();
for(const f of files){
  const src=fs.readFileSync(f,'utf8').split('\n');const alias={};
  src.forEach((l,i)=>{const m=l.match(/^\s*(?:final|var)\s+(\w+)\s*=\s*(?:this\.)?(\w+)\s*;/);if(m&&FIELDS.includes(m[2]))alias[m[1]]=[m[2],i];});
  src.forEach((l,i)=>{
    for(const m of l.matchAll(new RegExp('\\b('+FIELDS.join('|')+')[?!]?\\.(\\w+)','g')))add(m[1],m[2],f,i);
    for(const [a,[fld,ai]] of Object.entries(alias))if(i>ai)for(const m of l.matchAll(new RegExp('\\b'+a+'[?!]?\\.(\\w+)','g')))add(fld,m[1],f,i);
  });
}
function add(fld,mem,f,i){const k=fld+'.'+mem;const e=cnt.get(k)||{n:0,files:new Set(),sites:[]};e.n++;e.files.add(path.basename(f));e.sites.push(path.relative(root,f).replace(/\\/g,'/')+':'+(i+1));cnt.set(k,e);}
for(const [k,e] of [...cnt].sort((a,b)=>a[0].localeCompare(b[0])))console.log(`${k}\t${e.n}\t${e.files.size}\t${e.sites.slice(0,6).join(' ')}`);
