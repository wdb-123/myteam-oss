package sale.myteam.android;

import java.math.BigInteger;
import java.nio.ByteBuffer;
import java.security.*;
import java.security.interfaces.ECPublicKey;
import java.security.spec.*;
import java.util.*;
import javax.crypto.*;
import javax.crypto.spec.*;
import static java.nio.charset.StandardCharsets.UTF_8;

/** Wire format shared with RemoteRelay.swift and website/remote.js. */
final class Channel {
    static String encode(byte[] bytes) { return Base64.getEncoder().encodeToString(bytes); }
    static byte[] decode(String text) { return Base64.getDecoder().decode(text); }

    static KeyPair generate() throws GeneralSecurityException {
        KeyPairGenerator g = KeyPairGenerator.getInstance("EC");
        g.initialize(new ECGenParameterSpec("secp256r1"));
        return g.generateKeyPair();
    }

    static byte[] point(KeyPair keys) {
        ECPoint p = ((ECPublicKey)keys.getPublic()).getW();
        byte[] out = new byte[65];
        out[0] = 4;
        int offset = 33;
        for (BigInteger v : new BigInteger[]{p.getAffineX(), p.getAffineY()}) {
            byte[] b = v.toByteArray();
            int n = Math.min(32, b.length);
            System.arraycopy(b, b.length - n, out, offset - n, n);
            offset += 32;
        }
        return out;
    }

    static PublicKey peer(String base64) throws GeneralSecurityException {
        byte[] raw = decode(base64);
        if (raw.length != 65 || raw[0] != 4) throw new InvalidKeyException();
        AlgorithmParameters parameters = AlgorithmParameters.getInstance("EC");
        parameters.init(new ECGenParameterSpec("secp256r1"));
        ECPoint point = new ECPoint(new BigInteger(1, Arrays.copyOfRange(raw,1,33)),
                                    new BigInteger(1, Arrays.copyOfRange(raw,33,65)));
        return KeyFactory.getInstance("EC").generatePublic(
            new ECPublicKeySpec(point, parameters.getParameterSpec(ECParameterSpec.class)));
    }

    static String confirmation(String macKey, String phoneKey) throws GeneralSecurityException {
        MessageDigest digest = MessageDigest.getInstance("SHA-256");
        digest.update("myteam-remote-code-v1".getBytes(UTF_8));
        digest.update(decode(macKey));
        long number = ByteBuffer.wrap(digest.digest(decode(phoneKey))).getInt() & 0xffffffffL;
        return String.format(Locale.ROOT,"%06d",number % 1000000);
    }

    final String mac, phone;
    private final SecretKey key;
    Channel(PrivateKey mine, String peer, String mac, String phone) throws GeneralSecurityException {
        this.mac = mac;
        this.phone = phone;
        KeyAgreement ecdh = KeyAgreement.getInstance("ECDH");
        ecdh.init(mine);
        ecdh.doPhase(peer(peer), true);
        Mac kdf = Mac.getInstance("HmacSHA256");
        kdf.init(new SecretKeySpec("myteam-remote-v1".getBytes(UTF_8),"HmacSHA256"));
        kdf.init(new SecretKeySpec(kdf.doFinal(ecdh.generateSecret()),"HmacSHA256"));
        kdf.update((mac + "|" + phone).getBytes(UTF_8));
        kdf.update((byte)1);
        key = new SecretKeySpec(kdf.doFinal(),"AES");
    }

    String seal(String json) throws GeneralSecurityException {
        Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
        c.init(Cipher.ENCRYPT_MODE,key);
        c.updateAAD((phone + ">" + mac).getBytes(UTF_8));
        byte[] payload = c.doFinal(json.getBytes(UTF_8));
        if (c.getIV().length != 12) throw new InvalidAlgorithmParameterException();
        return encode(ByteBuffer.allocate(12+payload.length).put(c.getIV()).put(payload).array());
    }

    String open(String body) throws GeneralSecurityException {
        byte[] raw = decode(body);
        if (raw.length < 28) throw new InvalidAlgorithmParameterException();
        Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
        c.init(Cipher.DECRYPT_MODE,key,new GCMParameterSpec(128,raw,0,12));
        c.updateAAD((mac + ">" + phone).getBytes(UTF_8));
        byte[] plain=c.doFinal(raw,12,raw.length-12);
        // Binary frame: marker, canonical 36-byte request UUID, big-endian offset, payload.
        if(plain.length>0&&plain[0]==1){
            if(plain.length<=41||plain.length>48041)throw new InvalidAlgorithmParameterException();
            String id=new String(plain,1,36,UTF_8);
            if(!UUID.fromString(id).toString().equalsIgnoreCase(id))throw new InvalidAlgorithmParameterException();
            int n=ByteBuffer.wrap(plain,37,4).getInt();
            return String.format(Locale.ROOT,"{\"v\":1,\"t\":\"paperBlock\",\"id\":\"%s\",\"n\":%d,\"bytes\":\"%s\"}",
                id,n,encode(Arrays.copyOfRange(plain,41,plain.length)));
        }
        return new String(plain,UTF_8);
    }
}
