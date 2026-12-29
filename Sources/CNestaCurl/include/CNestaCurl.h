// Thin non-variadic wrappers around libcurl (system copy, /usr/lib/libcurl) for Swift.
#pragma once
#include <curl/curl.h>

CURLcode nesta_curl_setopt_long(CURL *h, CURLoption opt, long value);
CURLcode nesta_curl_setopt_off(CURL *h, CURLoption opt, curl_off_t value);
CURLcode nesta_curl_setopt_str(CURL *h, CURLoption opt, const char *value);
CURLcode nesta_curl_setopt_ptr(CURL *h, CURLoption opt, void *value);
CURLcode nesta_curl_setopt_write(CURL *h, size_t (*fn)(char *, size_t, size_t, void *));
CURLcode nesta_curl_setopt_read(CURL *h, size_t (*fn)(char *, size_t, size_t, void *));
CURLcode nesta_curl_setopt_header(CURL *h, size_t (*fn)(char *, size_t, size_t, void *));
CURLcode nesta_curl_setopt_xferinfo(CURL *h, int (*fn)(void *, curl_off_t, curl_off_t, curl_off_t, curl_off_t));
CURLcode nesta_curl_getinfo_long(CURL *h, CURLINFO info, long *out);
CURLcode nesta_curl_getinfo_certinfo(CURL *h, struct curl_certinfo **out);
