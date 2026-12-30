untrusted comment: verify with openbsd-80-base.pub
RWSMSt0erHTctQx3dHNL2u/WEVCmXxWKA1b3nlYmp5mbEMyV/4gqttj+zUCT6l2H7HDEnI8Wwf5mnVgtGq2oexNoF9LX4McFOQw=

OpenBSD 8.0 errata 045, December 31, 2026:

smtpd(8) did not correctly check SMTP input, authentication state,
DNS names and failed memory allocations.

Apply by doing:
    signify -Vep /etc/signify/openbsd-80-base.pub -x 045_smtpdauth.patch.sig \
        -m - | (cd /usr/src && patch -p0)

And then rebuild and install smtpd and smtpctl:
    cd /usr/src/usr.sbin/smtpd
    make obj
    make
    make install
    rcctl restart smtpd

Index: usr.sbin/smtpd/dns.c
===================================================================
RCS file: /cvs/src/usr.sbin/smtpd/dns.c,v
diff -u -p -r1.93.2.1 dns.c
--- usr.sbin/smtpd/dns.c	22 Dec 2026 14:17:52 -0000	1.93.2.1
+++ usr.sbin/smtpd/dns.c	26 Dec 2026 00:17:30 -0000
@@ -230,7 +230,7 @@ dns_dispatch_mx(struct asr_result *ar, v
 	struct dns_header	 h;
 	struct dns_query	 q;
 	struct dns_rr		 rr;
-	char			 buf[512];
+	char			 buf[MAXDNAME];
 	size_t			 found, len;
 	int			 nullmx = 0;
 
@@ -251,8 +251,9 @@ dns_dispatch_mx(struct asr_result *ar, v
 	}
 
 	unpack_init(&pack, ar->ar_data, ar->ar_datalen);
-	unpack_header(&pack, &h);
-	unpack_query(&pack, &q);
+	if (unpack_header(&pack, &h) == -1 ||
+	    unpack_query(&pack, &q) == -1)
+		h.ancount = 0;
 
 	found = 0;
 	for (; h.ancount; h.ancount--) {
@@ -298,7 +299,7 @@ dns_dispatch_mx_preference(struct asr_re
 	struct dns_header	 h;
 	struct dns_query	 q;
 	struct dns_rr		 rr;
-	char			 buf[512];
+	char			 buf[MAXDNAME];
 	size_t			 len;
 	int			 error;
 
@@ -314,8 +315,9 @@ dns_dispatch_mx_preference(struct asr_re
 	else {
 		error = DNS_ENOTFOUND;
 		unpack_init(&pack, ar->ar_data, ar->ar_datalen);
-		unpack_header(&pack, &h);
-		unpack_query(&pack, &q);
+		if (unpack_header(&pack, &h) == -1 ||
+		    unpack_query(&pack, &q) == -1)
+			h.ancount = 0;
 		for (; h.ancount; h.ancount--) {
 			if (unpack_rr(&pack, &rr) == -1)
 				break;
Index: usr.sbin/smtpd/smtp_session.c
===================================================================
RCS file: /cvs/src/usr.sbin/smtpd/smtp_session.c,v
diff -u -p -r1.451 smtp_session.c
--- usr.sbin/smtpd/smtp_session.c	13 Sep 2026 19:14:41 -0000	1.451
+++ usr.sbin/smtpd/smtp_session.c	26 Dec 2026 00:17:30 -0000
@@ -33,7 +33,13 @@
 #include "log.h"
 #include "rfc5322.h"
 
-#define	SMTP_LINE_MAX			65535
+/*
+ * Purposefully less than IOBUF_MAX because we
+ * need to append some framing before sending
+ * a line to the filters.
+ */
+#define	SMTP_LINE_MAX			32768
+
 #define	DATA_HIWAT			65535
 #define	APPEND_DOMAIN_BUFFER_SIZE	SMTP_LINE_MAX
 
@@ -164,6 +170,7 @@ struct smtp_session {
 
 
 static int smtp_mailaddr(struct mailaddr *, char *, int, char **, const char *);
+static int smtp_valid_addrtype(const char *, const char *);
 static void smtp_session_init(void);
 static void smtp_lookup_servername(struct smtp_session *);
 static void smtp_getnameinfo_cb(void *, int, const char *, const char *);
@@ -594,8 +601,10 @@ smtp_session(struct listener *listener, 
 
 	if (io != NULL)
 		s->io = io;
-	else
-		s->io = io_new();
+	else if ((s->io = io_new()) == NULL) {
+		free(s);
+		return (-1);
+	}
 
 	io_set_callback(s->io, smtp_io, s);
 	io_set_fd(s->io, sock);
@@ -960,6 +969,7 @@ smtp_session_imsg(struct mproc *p, struc
 			    "result=permfail",
 			    s->id, user);
 			smtp_report_link_auth(s, user, "fail");
+			memset(s->username, 0, sizeof(s->username));
 			smtp_auth_failure_pause(s);
 			return;
 		}
@@ -969,6 +979,7 @@ smtp_session_imsg(struct mproc *p, struc
 			    "result=tempfail",
 			    s->id, user);
 			smtp_report_link_auth(s, user, "error");
+			memset(s->username, 0, sizeof(s->username));
 			smtp_reply(s, "421 %s Temporary failure",
 			    esc_code(ESC_STATUS_TEMPFAIL, ESC_OTHER_MAIL_SYSTEM_STATUS));
 		}
@@ -1165,6 +1176,17 @@ smtp_io(struct io *io, int evt, void *ar
 			return;
 		}
 
+		/* CR is only allowed as part of the CRLF line terminator. */
+		if (memchr(line, '\r', len) != NULL) {
+			s->flags |= SF_BADINPUT;
+			smtp_reply(s, "500 %s %s: Bare CR not allowed",
+			    esc_code(ESC_STATUS_PERMFAIL, ESC_SYNTAX_ERROR),
+			    esc_description(ESC_SYNTAX_ERROR));
+			smtp_enter_state(s, STATE_QUIT);
+			io_set_write(io);
+			return;
+		}
+
 		/* Must be a command */
 		if (strlcpy(s->cmd, line, sizeof(s->cmd)) >= sizeof(s->cmd)) {
 			s->flags |= SF_BADINPUT;
@@ -1945,9 +1967,6 @@ smtp_rfc4954_auth_plain(struct smtp_sess
 		user++; /* skip NUL */
 		if (user[strcspn(user, "\r\n")] != '\0')
 			goto abort;
-		if (strlcpy(s->username, user, sizeof(s->username))
-		    >= sizeof(s->username))
-			goto abort;
 
 		pass = memchr(user, '\0', len - (user - buf));
 		if (pass == NULL || pass >= buf + len - 1)
@@ -1956,6 +1975,10 @@ smtp_rfc4954_auth_plain(struct smtp_sess
 		if (pass[strcspn(pass, "\r\n")] != '\0')
 			goto abort;
 
+		if (strlcpy(s->username, user, sizeof(s->username))
+		    >= sizeof(s->username))
+			goto abort;
+
 		m_create(p_lka,  IMSG_SMTP_AUTHENTICATE, 0, 0, -1);
 		m_add_id(p_lka, s->id);
 		m_add_string(p_lka, s->listener->authtable);
@@ -1970,6 +1993,7 @@ smtp_rfc4954_auth_plain(struct smtp_sess
 	}
 
 abort:
+	memset(s->username, 0, sizeof(s->username));
 	smtp_reply(s, "501 %s %s: Syntax error",
 	    esc_code(ESC_STATUS_PERMFAIL, ESC_SYNTAX_ERROR),
 	    esc_description(ESC_SYNTAX_ERROR));
@@ -1993,11 +2017,17 @@ smtp_rfc4954_auth_login(struct smtp_sess
 
 	case STATE_AUTH_USERNAME:
 		memset(s->username, 0, sizeof(s->username));
-		if (base64_decode(arg, (unsigned char *)s->username,
-				  sizeof(s->username) - 1) == -1)
+		memset(buf, 0, sizeof(buf));
+		if (base64_decode(arg, (unsigned char *)buf,
+		    sizeof(buf) - 1) == -1)
 			goto abort;
 
-		if (s->username[strcspn(s->username, "\r\n")] != '\0')
+		if (buf[strcspn(buf, "\r\n")] != '\0')
+			goto abort;
+
+		/* Set the username only once it is valid. */
+		if (strlcpy(s->username, buf, sizeof(s->username))
+		    >= sizeof(s->username))
 			goto abort;
 
 		smtp_enter_state(s, STATE_AUTH_PASSWORD);
@@ -2027,6 +2057,7 @@ smtp_rfc4954_auth_login(struct smtp_sess
 	}
 
 abort:
+	memset(s->username, 0, sizeof(s->username));
 	smtp_reply(s, "501 %s %s: Syntax error",
 	    esc_code(ESC_STATUS_PERMFAIL, ESC_SYNTAX_ERROR),
 	    esc_description(ESC_SYNTAX_ERROR));
@@ -2224,6 +2255,20 @@ smtp_free(struct smtp_session *s, const 
 	smtp_collect();
 }
 
+/*
+ * The ORCPT addr-type is relayed as is: only allow printable ASCII.
+ */
+static int
+smtp_valid_addrtype(const char *s, const char *end)
+{
+	if (s == end)
+		return 0;
+	for (; s < end; s++)
+		if (*s < '!' || *s > '~')
+			return 0;
+	return 1;
+}
+
 static int
 smtp_mailaddr(struct mailaddr *maddr, char *line, int mailfrom, char **args,
     const char *domain)
@@ -2306,16 +2351,15 @@ smtp_tx(struct smtp_session *s)
 
 	TAILQ_INIT(&tx->rcpts);
 
-	s->tx = tx;
-	tx->session = s;
-
 	/* setup the envelope */
 	tx->evp.ss = s->ss;
 	(void)strlcpy(tx->evp.tag, s->listener->tag, sizeof(tx->evp.tag));
 	(void)strlcpy(tx->evp.smtpname, s->smtpname, sizeof(tx->evp.smtpname));
 	(void)strlcpy(tx->evp.hostname, s->rdns, sizeof tx->evp.hostname);
 	(void)strlcpy(tx->evp.helo, s->helo, sizeof(tx->evp.helo));
-	(void)strlcpy(tx->evp.username, s->username, sizeof(tx->evp.username));
+	if (s->flags & SF_AUTHENTICATED)
+		(void)strlcpy(tx->evp.username, s->username,
+		    sizeof(tx->evp.username));
 
 	if (s->flags & SF_BOUNCE)
 		tx->evp.flags |= EF_BOUNCE;
@@ -2329,6 +2373,9 @@ smtp_tx(struct smtp_session *s)
 		return 0;
 	}
 
+	s->tx = tx;
+	tx->session = s;
+
 	return 1;
 }
 
@@ -2391,6 +2438,14 @@ smtp_tx_mail_from(struct smtp_tx *tx, co
 				tx->evp.dsn_ret = DSN_RETFULL;
 		} else if (ADVERTISE_EXT_DSN(tx->session) && strncasecmp(opt, "ENVID=", 6) == 0) {
 			opt += 6;
+			if (!valid_xtext(opt)) {
+				smtp_reply(tx->session,
+				    "501 %s %s: ENVID syntax error",
+				    esc_code(ESC_STATUS_PERMFAIL, ESC_INVALID_COMMAND_ARGUMENTS),
+				    esc_description(ESC_INVALID_COMMAND_ARGUMENTS));
+				smtp_tx_free(tx);
+				return;
+			}
 			if (strlcpy(tx->evp.dsn_envid, opt, sizeof(tx->evp.dsn_envid))
 			    >= sizeof(tx->evp.dsn_envid)) {
 				smtp_reply(tx->session,
@@ -2491,6 +2546,7 @@ smtp_tx_rcpt_to(struct smtp_tx *tx, cons
 			opt += 6;
 
 			if ((p = strchr(opt, ';')) == NULL ||
+			    !smtp_valid_addrtype(opt, p) ||
 			    !valid_xtext(p + 1) ||
 			    strlcpy(tx->evp.dsn_orcpt, opt, len) >= len) {
 				smtp_reply(tx->session,
@@ -2799,9 +2855,11 @@ smtp_message_begin(struct smtp_tx *tx)
 		    (s->flags & SF_VERIFIED) ? "YES" : "NO");
 
 		if (s->listener->flags & F_RECEIVEDAUTH) {
-			m_printf(tx, " auth=%s",
-			    s->username[0] ? "yes" : "no");
-			if (s->username[0])
+			int auth = (s->flags & SF_AUTHENTICATED) &&
+			    s->username[0] != '\0';
+
+			m_printf(tx, " auth=%s", auth ? "yes" : "no");
+			if (auth)
 				m_printf(tx, " user=%s", s->username);
 		}
 	}
Index: usr.sbin/smtpd/spfwalk.c
===================================================================
RCS file: /cvs/src/usr.sbin/smtpd/spfwalk.c,v
diff -u -p -r1.21.2.1 spfwalk.c
--- usr.sbin/smtpd/spfwalk.c	22 Dec 2026 14:17:52 -0000	1.21.2.1
+++ usr.sbin/smtpd/spfwalk.c	26 Dec 2026 00:17:31 -0000
@@ -147,8 +147,9 @@ dispatch_record(struct asr_result *ar, v
 		goto end;
 
 	unpack_init(&pack, ar->ar_data, ar->ar_datalen);
-	unpack_header(&pack, &h);
-	unpack_query(&pack, &q);
+	if (unpack_header(&pack, &h) == -1 ||
+	    unpack_query(&pack, &q) == -1)
+		goto end;
 
 	for (; h.ancount; h.ancount--) {
 		if (unpack_rr(&pack, &rr) == -1)
@@ -164,7 +165,7 @@ dispatch_txt(struct dns_rr *rr, struct t
 {
 	char buf[4096];
 	char *argv[512];
-	char buf2[512];
+	char buf2[MAXDNAME];
 	size_t len;
 	struct target ltgt;
 	struct in6_addr ina;
@@ -274,7 +275,7 @@ dispatch_txt(struct dns_rr *rr, struct t
 void
 dispatch_mx(struct dns_rr *rr, struct target *tgt)
 {
-	char buf[512];
+	char buf[MAXDNAME];
 	size_t len;
 	struct target ltgt;
 
Index: usr.sbin/smtpd/unpack_dns.c
===================================================================
RCS file: /cvs/src/usr.sbin/smtpd/unpack_dns.c,v
diff -u -p -r1.5.4.1 unpack_dns.c
--- usr.sbin/smtpd/unpack_dns.c	22 Dec 2026 14:17:52 -0000	1.5.4.1
+++ usr.sbin/smtpd/unpack_dns.c	26 Dec 2026 00:17:31 -0000
@@ -27,6 +27,8 @@ static int unpack_inaddr(struct unpack *
 static int unpack_in6addr(struct unpack *, struct in6_addr *);
 static int unpack_dname(struct unpack *, char *, size_t);
 
+static int dname_check_label(const unsigned char *, size_t);
+
 void
 unpack_init(struct unpack *unpack, const char *buf, size_t len)
 {
@@ -140,25 +142,31 @@ unpack_rr(struct unpack *p, struct dns_r
 	return (p->err) ? (-1) : (0);
 }
 
+static int
+dname_check_label(const unsigned char *s, size_t l)
+{
+	if (l == 0 || l > 63)
+		return (-1);
+
+	return (0);
+}
+
 ssize_t
 dname_expand(const unsigned char *data, size_t len, size_t offset,
     size_t *newoffset, char *dst, size_t max)
 {
-	size_t		 n, count, end, ptr, start;
+	size_t		 n, end, ptr, start;
 	ssize_t		 res;
 
+	if (offset >= len)
+		return (-1);
+
 	res = 0;
 	end = start = offset;
 
-	for (;;) {
-		if (offset >= len)
-			return (-1);
-
-		if (!(n = data[offset]))
-			break;
-
+	for (; (n = data[offset]); ) {
 		if ((n & 0xc0) == 0xc0) {
-			if (offset + 2 > len)
+			if (offset + 1 >= len)
 				return (-1);
 			ptr = 256 * (n & ~0xc0) + data[offset + 1];
 			if (ptr >= start)
@@ -168,15 +176,19 @@ dname_expand(const unsigned char *data, 
 			offset = start = ptr;
 			continue;
 		}
-		if (offset + n + 1 > len)
+		if (offset + n + 1 >= len)
+			return (-1);
+
+		if (dname_check_label(data + offset + 1, n) == -1)
 			return (-1);
 
 		/* copy n + at offset+1 */
-		if (dst != NULL && max != 0) {
-			count = (max < n + 1) ? (max) : (n + 1);
-			memmove(dst, data + offset, count);
-			dst += count;
-			max -= count;
+		if (dst != NULL) {
+			if (max < n + 1)
+				return (-1);
+			memmove(dst, data + offset, n + 1);
+			dst += n + 1;
+			max -= n + 1;
 		}
 		res += n + 1;
 		offset += n + 1;
@@ -186,8 +198,11 @@ dname_expand(const unsigned char *data, 
 	if (end < offset + 1)
 		end = offset + 1;
 
-	if (dst != NULL && max != 0)
+	if (dst != NULL) {
+		if (max < 1)
+			return (-1);
 		dst[0] = 0;
+	}
 	if (newoffset)
 		*newoffset = end;
 	return (res + 1);
@@ -196,12 +211,16 @@ dname_expand(const unsigned char *data, 
 char *
 print_dname(const char *_dname, char *buf, size_t max)
 {
-	const unsigned char *dname = _dname;
-	char    *res;
-	size_t   left, count;
+	const unsigned char	*dname = _dname;
+	unsigned char		 c;
+	char			*res;
+	size_t			 left, count;
+
+	if (max == 0)
+		return (buf);
 
 	if (_dname[0] == 0) {
-		(void)strlcpy(buf, ".", max);
+		strlcpy(buf, ".", max);
 		return buf;
 	}
 
@@ -209,10 +228,29 @@ print_dname(const char *_dname, char *bu
 	left = max - 1;
 	while (dname[0] && left) {
 		count = (dname[0] < (left - 1)) ? dname[0] : (left - 1);
-		memmove(buf, dname + 1, count);
-		dname += dname[0] + 1;
-		left -= count;
-		buf += count;
+		if (left < 4 * count) {
+			*res = '\0';
+			return res;
+		}
+		dname++;
+		while (count > 0) {
+			c = *dname++;
+			count--;
+			if ( c == '\\') {
+				*buf++ = '\\';
+				*buf++ = '\\';
+				left -= 2;
+			} else if (c > 0x20 && c < 0x7f) {
+				*buf++ = c;
+				left--;
+			} else {
+				*buf++ = '\\';
+				*buf++ = '0' + ((c / 100) % 10);
+				*buf++ = '0' + ((c / 10) % 10);
+				*buf++ = '0' + (c % 10);
+				left -= 4;
+			}
+		}
 		if (left) {
 			left -= 1;
 			*buf++ = '.';
