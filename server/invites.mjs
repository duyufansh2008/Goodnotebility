import { generateKeyPairSync, randomBytes, scryptSync } from 'node:crypto';
import { writeFileSync } from 'node:fs';

// Read the two invitations from stdin. The verifier file belongs outside the web root.
export function makeInvites(user,admin){
  if(typeof user!=='string' || typeof admin!=='string' || !user || !admin || user===admin)throw Error('需要两个不同的邀请码');
  const salt=randomBytes(20).toString('hex');
  const {privateKey,publicKey}=generateKeyPairSync('ed25519');
  return {credentials:{salt,user:scryptSync(user,salt,32).toString('hex'),admin:scryptSync(admin,salt,32).toString('hex'),
    key:privateKey.export({format:'jwk'})},publicKey:publicKey.export({format:'jwk'})};
}
if(import.meta.main){
  const chunks=[];for await(const chunk of process.stdin)chunks.push(chunk);
  const {user,admin}=JSON.parse(Buffer.concat(chunks));
  const pair=makeInvites(user,admin);
  writeFileSync(process.argv[2],JSON.stringify(pair.credentials),{mode:0o600,flag:'wx'});
  writeFileSync(process.argv[3],JSON.stringify(pair.publicKey)+'\n');
}
