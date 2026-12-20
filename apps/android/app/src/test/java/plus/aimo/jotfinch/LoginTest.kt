package plus.aimo.jotfinch

import org.junit.Assert.*
import org.junit.Test

class LoginTest {
    @Test fun pkceS256AndState() {
        // RFC 7636 appendix B, public test vector.
        assertEquals("E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
            challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"))
        val attempt=LoginAttempt("https://example.org")
        val url=attempt.url(true)
        assertEquals(43,attempt.verifier.length)
        assertEquals(43,attempt.state.length)
        assertFalse(attempt.verifier in url)
        assertTrue(url.contains("client=android&challenge=" + challenge(attempt.verifier)))
        assertTrue(url.contains("&state=" + attempt.state + "&switch=1"))
        assertEquals(url, LoginAttempt.decode(attempt.encode()).url(true))
        assertNotEquals(attempt.state,LoginAttempt(attempt.root).state)
    }

    @Test fun rejectWrongCallbackRoutesReplayAndExpiredStates() {
        val attempt=LoginAttempt("https://example.org",started=100L)
        val params="?state=" + attempt.state + "&code=sample"
        val expected="jotfinch://auth/callback"
        assertEquals("sample", attempt.validatedCode(expected + params,200L))
        assertNull(attempt.validatedCode(expected + params,601000L))
        listOf("other://auth/callback","jotfinch://other/callback","jotfinch://auth:123/callback",
            "jotfinch://auth/callback/sub","jotfinch://x@auth/callback","jotfinch://auth/%63allback")
            .forEach { assertNull(attempt.validatedCode(it+params,200L)) }
        listOf("?state=bad&code=sample",params+"&state=dup",params+"&code=dup",
            params+"#fragment",params+"&error=abort","?state="+attempt.state+"&error=denied")
            .forEach { assertNull(attempt.validatedCode(expected+it,200L)) }
    }

    @Test fun namespaceBindsServerAndUserIdOnly() {
        val a=Account("https://example.org","a","user@example.org","甲")
        val b=a.copy(id="b")
        assertNotEquals(a.scope,b.scope)
        assertNotEquals(a.scope,a.copy(root="https://other.example.org").scope)
        assertEquals(a.scope,a.copy(name="变更后",email="new@example.org").scope)
        assertTrue(a.copy(id="../path").scope.matches(Regex("[A-Za-z0-9_-]{43}")))
    }
}
