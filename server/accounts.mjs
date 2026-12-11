import { createPrivateKey, createPublicKey, generateKeyPairSync, randomBytes, scryptSync } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';

// The verifier file belongs outside the web root. The site only needs the public key.
export function makeAccounts({user,admin},previousKey){
  const valid=value=>typeof value==='string' && value.length>0 && value.length<=128;
  for(const account of [user,admin]){
    if(!valid(account?.username) || !valid(account?.password))throw Error('帐号和密码长度须为 1 至 128 个字符');
  }
  if(user.username===admin.username)throw Error('普通用户和管理员须使用不同帐号');
  function verifier({username,password}){
    const salt=randomBytes(20).toString('hex');
    return {username,salt,hash:scryptSync(password,salt,32).toString('hex')};
  }
  const privateKey=previousKey
    ? createPrivateKey({key:previousKey,format:'jwk'})
    : generateKeyPairSync('ed25519').privateKey;
  return {
    credentials:{user:verifier(user),admin:verifier(admin),key:privateKey.export({format:'jwk'})},
    publicKey:createPublicKey(privateKey).export({format:'jwk'})
  };
}

if(import.meta.main){
  const chunks=[];for await(const chunk of process.stdin)chunks.push(chunk);
  const [credentialPath,publicKeyPath,previousCredentialPath]=process.argv.slice(2);
  const previousKey=previousCredentialPath && JSON.parse(readFileSync(previousCredentialPath,'utf8')).key;
  const {credentials,publicKey}=makeAccounts(JSON.parse(Buffer.concat(chunks)),previousKey);
  writeFileSync(credentialPath,JSON.stringify(credentials),{mode:0o600,flag:'wx'});
  writeFileSync(publicKeyPath,JSON.stringify(publicKey)+'\n');
}
