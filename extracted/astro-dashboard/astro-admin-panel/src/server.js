const express = require('express');
const helmet = require('helmet');
const bcrypt = require('bcryptjs');
const jwt = require('jsonwebtoken');
const Database = require('better-sqlite3');
const multer = require('multer');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const app = express();
const PORT = Number(process.env.PORT || 3000);
const DATA = path.resolve(process.env.DATA_DIR || './data');
const UPLOADS = path.join(DATA, 'uploads');
fs.mkdirSync(UPLOADS, {recursive:true});
if (!process.env.JWT_SECRET || !process.env.ADMIN_INITIAL_PASSWORD) {
  console.warn('Set JWT_SECRET and ADMIN_INITIAL_PASSWORD before public deployment.');
}
const SECRET = process.env.JWT_SECRET || 'development-only-change-this-secret';
const db = new Database(path.join(DATA, 'astro.sqlite'));
db.pragma('journal_mode = WAL');
db.exec(`
CREATE TABLE IF NOT EXISTS users(id INTEGER PRIMARY KEY, username TEXT UNIQUE NOT NULL, password_hash TEXT NOT NULL, role TEXT NOT NULL CHECK(role IN ('admin','seller')), active INTEGER NOT NULL DEFAULT 1, created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP);
CREATE TABLE IF NOT EXISTS games(id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, slug TEXT NOT NULL UNIQUE, enabled INTEGER NOT NULL DEFAULT 1, created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP);
CREATE TABLE IF NOT EXISTS assets(id INTEGER PRIMARY KEY, game_id INTEGER NOT NULL REFERENCES games(id), name TEXT NOT NULL, stored_name TEXT NOT NULL UNIQUE, mime TEXT, size INTEGER NOT NULL, created_by INTEGER REFERENCES users(id), created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP);
CREATE TABLE IF NOT EXISTS updates(id INTEGER PRIMARY KEY, game_id INTEGER REFERENCES games(id), title TEXT NOT NULL, message TEXT NOT NULL, kind TEXT NOT NULL DEFAULT 'File Updated', created_by INTEGER REFERENCES users(id), created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP);
CREATE TABLE IF NOT EXISTS keys(id INTEGER PRIMARY KEY, key_hash TEXT NOT NULL UNIQUE, key_preview TEXT NOT NULL, game_id INTEGER REFERENCES games(id), duration_hours INTEGER NOT NULL, status TEXT NOT NULL DEFAULT 'unused', created_by INTEGER REFERENCES users(id), assigned_to INTEGER REFERENCES users(id), created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, expires_at TEXT);
CREATE TABLE IF NOT EXISTS logs(id INTEGER PRIMARY KEY, actor_id INTEGER, action TEXT NOT NULL, details TEXT NOT NULL, created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP);
`);
if (!db.prepare('SELECT id FROM users WHERE username=?').get('admin')) {
  const pw = process.env.ADMIN_INITIAL_PASSWORD || crypto.randomBytes(12).toString('hex');
  db.prepare('INSERT INTO users(username,password_hash,role) VALUES(?,?,?)').run('admin', bcrypt.hashSync(pw, 12), 'admin');
  if (!process.env.ADMIN_INITIAL_PASSWORD) console.log('Initial admin password (save it now):', pw);
}
for (const [name,slug] of [['Free Fire','free-fire'],['Free Fire India','free-fire-india'],['Free Fire Vietnam','free-fire-vietnam']]) {
  db.prepare('INSERT OR IGNORE INTO games(name,slug) VALUES(?,?)').run(name,slug);
}
app.use(helmet({contentSecurityPolicy:false}));
app.use(express.json({limit:'1mb'}));
app.use(express.static(path.join(__dirname,'..','public')));
const log = (actor, action, details='') => db.prepare('INSERT INTO logs(actor_id,action,details) VALUES(?,?,?)').run(actor?.id || null, action, String(details).slice(0,1000));
const auth = (req,res,next) => { try { const token=(req.headers.authorization||'').replace(/^Bearer\s+/,''); req.user=jwt.verify(token,SECRET); const u=db.prepare('SELECT id,username,role,active FROM users WHERE id=?').get(req.user.id); if(!u||!u.active) return res.status(401).json({error:'Account unavailable'}); req.user=u; next(); } catch {res.status(401).json({error:'Please sign in'});} };
const admin = (req,res,next) => req.user.role==='admin'?next():res.status(403).json({error:'Admin access required'});
const wrap = fn => (req,res)=>{try{fn(req,res)}catch(e){console.error(e);res.status(400).json({error:e.message||'Request failed'});}};
app.post('/api/login',wrap((req,res)=>{const {username,password}=req.body||{};const u=db.prepare('SELECT * FROM users WHERE username=?').get(String(username||''));if(!u||!u.active||!bcrypt.compareSync(String(password||''),u.password_hash))return res.status(401).json({error:'Incorrect username or password'});const token=jwt.sign({id:u.id},SECRET,{expiresIn:'12h'});log(u,'LOGIN','Signed in');res.json({token,user:{id:u.id,username:u.username,role:u.role}});}));
app.get('/api/me',auth,(req,res)=>res.json({user:req.user}));
app.post('/api/password',auth,wrap((req,res)=>{const {currentPassword,newPassword}=req.body||{};const u=db.prepare('SELECT * FROM users WHERE id=?').get(req.user.id);if(!bcrypt.compareSync(String(currentPassword||''),u.password_hash))return res.status(400).json({error:'Current password is incorrect'});if(String(newPassword||'').length<10)return res.status(400).json({error:'Use at least 10 characters'});db.prepare('UPDATE users SET password_hash=? WHERE id=?').run(bcrypt.hashSync(newPassword,12),u.id);log(u,'PASSWORD_CHANGED','Password updated');res.json({ok:true});}));
app.get('/api/overview',auth,(req,res)=>{res.json({games:db.prepare('SELECT COUNT(*) n FROM games').get().n,assets:db.prepare('SELECT COUNT(*) n FROM assets').get().n,keys:db.prepare('SELECT COUNT(*) n FROM keys').get().n,unused:db.prepare("SELECT COUNT(*) n FROM keys WHERE status='unused'").get().n,updates:db.prepare('SELECT COUNT(*) n FROM updates').get().n,users:db.prepare('SELECT COUNT(*) n FROM users').get().n,latest:db.prepare('SELECT l.*,u.username FROM logs l LEFT JOIN users u ON u.id=l.actor_id ORDER BY l.id DESC LIMIT 8').all()});});
app.get('/api/games',auth,(req,res)=>res.json(db.prepare('SELECT g.*, (SELECT COUNT(*) FROM assets a WHERE a.game_id=g.id) asset_count FROM games g ORDER BY g.id').all()));
app.post('/api/games',auth,admin,wrap((req,res)=>{const name=String(req.body.name||'').trim();if(name.length<2||name.length>60)throw Error('Game name must be 2–60 characters');const slug=name.toLowerCase().replace(/[^a-z0-9]+/g,'-').replace(/^-|-$/g,'');const r=db.prepare('INSERT INTO games(name,slug) VALUES(?,?)').run(name,slug);log(req.user,'GAME_CREATED',name);res.json({id:r.lastInsertRowid});}));
app.patch('/api/games/:id',auth,admin,wrap((req,res)=>{const g=db.prepare('SELECT * FROM games WHERE id=?').get(req.params.id);if(!g)throw Error('Game not found');const enabled=req.body.enabled===undefined?g.enabled:(req.body.enabled?1:0);db.prepare('UPDATE games SET enabled=? WHERE id=?').run(enabled,g.id);log(req.user,'GAME_STATUS',`${g.name}: ${enabled?'enabled':'disabled'}`);res.json({ok:true});}));
const upload=multer({storage:multer.diskStorage({destination:UPLOADS,filename:(req,file,cb)=>cb(null,crypto.randomUUID()+path.extname(file.originalname).slice(0,12))}),limits:{fileSize:100*1024*1024}});
app.get('/api/assets',auth,(req,res)=>res.json(db.prepare('SELECT a.*,g.name game_name,u.username uploaded_by FROM assets a JOIN games g ON g.id=a.game_id LEFT JOIN users u ON u.id=a.created_by ORDER BY a.id DESC').all()));
app.post('/api/assets',auth,upload.single('file'),wrap((req,res)=>{if(!req.file)throw Error('Choose a file');const game=db.prepare('SELECT id FROM games WHERE id=? AND enabled=1').get(req.body.game_id);if(!game){fs.unlinkSync(req.file.path);throw Error('Select an enabled game');}const name=String(req.body.name||req.file.originalname).trim().slice(0,120);const r=db.prepare('INSERT INTO assets(game_id,name,stored_name,mime,size,created_by) VALUES(?,?,?,?,?,?)').run(game.id,name,req.file.filename,req.file.mimetype,req.file.size,req.user.id);log(req.user,'ASSET_UPLOADED',name);res.json({id:r.lastInsertRowid});}));
app.get('/api/assets/:id/download',auth,wrap((req,res)=>{const a=db.prepare('SELECT * FROM assets WHERE id=?').get(req.params.id);if(!a)throw Error('File not found');const p=path.join(UPLOADS,a.stored_name);if(!fs.existsSync(p))throw Error('Stored file is missing');log(req.user,'ASSET_DOWNLOADED',a.name);res.download(p,a.name);}));
app.patch('/api/assets/:id',auth,admin,wrap((req,res)=>{const name=String(req.body.name||'').trim();if(!name||name.length>120)throw Error('Enter a valid file name');db.prepare('UPDATE assets SET name=? WHERE id=?').run(name,req.params.id);log(req.user,'ASSET_RENAMED',name);res.json({ok:true});}));
app.delete('/api/assets/:id',auth,admin,wrap((req,res)=>{const a=db.prepare('SELECT * FROM assets WHERE id=?').get(req.params.id);if(!a)throw Error('File not found');db.prepare('DELETE FROM assets WHERE id=?').run(a.id);const p=path.join(UPLOADS,a.stored_name);if(fs.existsSync(p))fs.unlinkSync(p);log(req.user,'ASSET_DELETED',a.name);res.json({ok:true});}));
app.get('/api/updates',auth,(req,res)=>res.json(db.prepare('SELECT x.*,g.name game_name,u.username created_by_name FROM updates x LEFT JOIN games g ON g.id=x.game_id LEFT JOIN users u ON u.id=x.created_by ORDER BY x.id DESC').all()));
app.post('/api/updates',auth,admin,wrap((req,res)=>{const title=String(req.body.title||'').trim(),message=String(req.body.message||'').trim(),kind=String(req.body.kind||'File Updated');if(!title||!message)throw Error('Title and message are required');if(!['File Updated','File Changes','New File Added','Maintenance'].includes(kind))throw Error('Invalid update type');const gameId=req.body.game_id?Number(req.body.game_id):null;const r=db.prepare('INSERT INTO updates(game_id,title,message,kind,created_by) VALUES(?,?,?,?,?)').run(gameId,title,message,kind,req.user.id);log(req.user,'UPDATE_PUBLISHED',title);res.json({id:r.lastInsertRowid});}));
app.get('/api/keys',auth,(req,res)=>res.json(db.prepare('SELECT k.id,k.key_preview,k.duration_hours,k.status,k.created_at,k.expires_at,g.name game_name,u.username created_by_name FROM keys k LEFT JOIN games g ON g.id=k.game_id LEFT JOIN users u ON u.id=k.created_by ORDER BY k.id DESC LIMIT 500').all()));
app.post('/api/keys',auth,wrap((req,res)=>{const duration=Number(req.body.duration_hours),gameId=req.body.game_id?Number(req.body.game_id):null,qty=Math.min(25,Math.max(1,Number(req.body.quantity)||1));if(!Number.isInteger(duration)||duration<1||duration>8760)throw Error('Duration must be 1–8760 hours');if(gameId&&!db.prepare('SELECT id FROM games WHERE id=?').get(gameId))throw Error('Unknown game');const made=[];const insert=db.prepare('INSERT INTO keys(key_hash,key_preview,game_id,duration_hours,created_by) VALUES(?,?,?,?,?)');const tx=db.transaction(()=>{for(let i=0;i<qty;i++){const raw='ASTRO-'+crypto.randomBytes(3).toString('hex').toUpperCase()+'-'+crypto.randomBytes(3).toString('hex').toUpperCase()+'-'+crypto.randomBytes(3).toString('hex').toUpperCase();insert.run(crypto.createHash('sha256').update(raw).digest('hex'),raw.slice(-5),gameId,duration,req.user.id);made.push(raw);}});tx();log(req.user,'KEYS_CREATED',`${qty} key(s), ${duration} hours`);res.json({keys:made});}));
app.get('/api/users',auth,admin,(req,res)=>res.json(db.prepare('SELECT id,username,role,active,created_at FROM users ORDER BY id').all()));
app.post('/api/users',auth,admin,wrap((req,res)=>{const username=String(req.body.username||'').trim(),password=String(req.body.password||''),role=req.body.role;if(!/^[a-zA-Z0-9_.-]{3,32}$/.test(username))throw Error('Username must be 3–32 safe characters');if(password.length<10)throw Error('Password must be at least 10 characters');if(!['admin','seller'].includes(role))throw Error('Invalid role');const r=db.prepare('INSERT INTO users(username,password_hash,role) VALUES(?,?,?)').run(username,bcrypt.hashSync(password,12),role);log(req.user,'USER_CREATED',`${username} (${role})`);res.json({id:r.lastInsertRowid});}));
app.patch('/api/users/:id',auth,admin,wrap((req,res)=>{if(Number(req.params.id)===req.user.id)throw Error('You cannot disable your own account here');db.prepare('UPDATE users SET active=? WHERE id=?').run(req.body.active?1:0,req.params.id);log(req.user,'USER_STATUS',`User ${req.params.id}: ${req.body.active?'active':'disabled'}`);res.json({ok:true});}));
app.get('/api/logs',auth,(req,res)=>res.json(db.prepare('SELECT l.*,u.username FROM logs l LEFT JOIN users u ON u.id=l.actor_id ORDER BY l.id DESC LIMIT 300').all()));
app.get('/api/client/manifest/:slug',wrap((req,res)=>{const g=db.prepare('SELECT * FROM games WHERE slug=? AND enabled=1').get(req.params.slug);if(!g)return res.status(404).json({error:'Game unavailable'});res.json({game:g.name,updates:db.prepare('SELECT title,message,kind,created_at FROM updates WHERE game_id IS NULL OR game_id=? ORDER BY id DESC LIMIT 20').all(g.id),files:db.prepare('SELECT id,name,size,mime,created_at FROM assets WHERE game_id=? ORDER BY id DESC').all(g.id)});}));
app.listen(PORT,()=>console.log(`ASTRO ADMIN PANEL listening on ${PORT}`));
