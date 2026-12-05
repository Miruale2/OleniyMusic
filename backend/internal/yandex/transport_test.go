package yandex

import (
	"net"
	"testing"
)

func TestSSRFRejectsPrivateAndMetadataAddresses(t *testing.T) {
	for _, value := range []string{"127.0.0.1", "10.0.0.1", "192.168.1.2", "172.16.0.2", "169.254.169.254", "100.100.100.200", "::1", "fe80::1", "fd00::1", "0.0.0.0", "224.0.0.1", "::ffff:127.0.0.1"} {
		if publicAddress(net.ParseIP(value)) {
			t.Fatal("private IP allowed", value)
		}
	}
	for _, value := range []string{"8.8.8.8", "1.1.1.1", "2606:4700:4700::1111"} {
		if !publicAddress(net.ParseIP(value)) {
			t.Fatal("public address blocked", value)
		}
	}
}
