package dev.palmdeck;

import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import java.security.KeyPairGenerator;
import java.security.KeyStore;
import java.security.PrivateKey;
import java.security.Signature;
import java.security.cert.Certificate;
import java.security.spec.ECGenParameterSpec;

/** 首次选择记住时在系统内创建专用密钥。连接只用密钥句柄签名。 */
final class DeviceKey implements Link.Identity {
    private static final String STORE = "AndroidKeyStore";
    private static final String ALIAS = "dev.palmdeck.home.v1";

    private static KeyStore store() throws Exception {
        KeyStore keys = KeyStore.getInstance(STORE);
        keys.load(null);
        return keys;
    }

    @Override public byte[] publicKey() throws Exception {
        Certificate certificate = store().getCertificate(ALIAS);
        if (certificate != null) return certificate.getPublicKey().getEncoded();
        KeyPairGenerator generator = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, STORE);
        generator.initialize(new KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN)
                .setAlgorithmParameterSpec(new ECGenParameterSpec("secp256r1"))
                .setDigests(KeyProperties.DIGEST_SHA256)
                .build());
        return generator.generateKeyPair().getPublic().getEncoded();
    }

    @Override public byte[] sign(byte[] challenge) throws Exception {
        PrivateKey key = (PrivateKey)store().getKey(ALIAS, null);
        if (key == null) throw new IllegalStateException("找不到本机配对密钥");
        Signature signer = Signature.getInstance("SHA256withECDSA");
        signer.initSign(key);
        signer.update(challenge);
        return signer.sign();
    }
}
