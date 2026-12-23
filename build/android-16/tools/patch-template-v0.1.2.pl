#!/usr/bin/perl
# Streaming patcher: upgrades redroid16_x86_64_pve_template.tar.zst from
# a16-v0.1.0-preview OR a16-v0.1.1 to the a16-v0.1.2 boot-fix template
# without extracting the ~2.6 GiB rootfs.
#
# Usage:
#   zstd -dc redroid16_x86_64_pve_template[ _v0.1.1 ].tar.zst \
#     | perl patch-template-v0.1.2.pl \
#     | zstd -T0 -9 -o redroid16_x86_64_pve_template_v0.1.2.tar.zst
#
# What it changes (ustar tar on STDIN -> STDOUT, every other member is copied verbatim):
#   1. /system/etc/init/hw/init.rc: insert the /dev/ptmx pairing commands at the very
#      top of the FIRST `on early-init` action. v0.1.1 appended them to init.environ.rc,
#      but init.rc's own early-init (line 15) runs first and linkerconfig still failed
#      with exit(255). Any v0.1.1 block appended to /init.environ.rc is removed.
#   2. /system/etc/cgroups.json: memory controller MaxActivationDepth 3 -> 0
#      (v0.1.0 only; v0.1.1 already has this).
#   3. /system/etc/init/keystore2.rc: rlimit memlock unlimited -> 8388608 8388608
#      (v0.1.0 only; v0.1.1 already has this).
# sys:rw is a host-side runtime setting (deploy/pve-configure-redroid.py 1.2.3), not
# stored in the template archive.
use strict;
use warnings;

binmode STDIN;
binmode STDOUT;

my $INIT_BLOCK = <<'EOF';
    # redroid-pve: pair /dev/ptmx with the devpts mounted at /dev/pts so that
    # init's logwrap PTY children work on privileged LXC (fixes linkerconfig exit 255).
    umount /dev/ptmx
    rm /dev/ptmx
    symlink /dev/pts/ptmx /dev/ptmx
    chmod 0666 /dev/pts/ptmx
EOF

my $ENV_APPEND = <<'EOF';
# redroid-pve: pair /dev/ptmx with the devpts mounted at /dev/pts so that
# init's logwrap PTY children work on privileged LXC (fixes linkerconfig exit 255).
on early-init
    umount /dev/ptmx
    rm /dev/ptmx
    symlink /dev/pts/ptmx /dev/ptmx
    chmod 0666 /dev/pts/ptmx
EOF

my %seen;

sub read_full {
    my ($len) = @_;
    my $buf = '';
    while (length($buf) < $len) {
        my $r = read(STDIN, my $chunk, $len - length($buf));
        return $buf if !defined($r) || $r == 0;
        $buf .= $chunk;
    }
    return $buf;
}

while (1) {
    my $h = read_full(512);
    last if length($h) < 512;
    if ($h eq ("\0" x 512)) {
        print $h;
        while (1) {
            my $r = read(STDIN, my $buf, 1048576);
            last if !defined($r) || $r == 0;
            print $buf;
        }
        last;
    }
    my $name = substr($h, 0, 100);
    $name =~ s/\0.*//s;
    my $prefix = substr($h, 345, 155);
    $prefix =~ s/\0.*//s;
    my $full = length($prefix) ? "$prefix/$name" : $name;
    my $sfield = substr($h, 124, 12);
    my $size = oct($sfield);
    my $type = substr($h, 156, 1);
    my $pad = (512 - ($size % 512)) % 512;
    my $data = read_full($size);
    die "short read for $full\n" if length($data) != $size;
    my $padding = read_full($pad);

    my $modified = 0;
    if ($full eq 'system/etc/init/hw/init.rc') {
        if (index($data, 'symlink /dev/pts/ptmx /dev/ptmx') < 0) {
            my $header = "on early-init\n";
            my $pos = index($data, $header);
            die "init.rc: 'on early-init' not found\n" if $pos < 0;
            my $insert_at = $pos + length($header);
            my $apex = index($data, 'exec_start apexd-bootstrap');
            die "init.rc: apexd-bootstrap not found\n" if $apex < 0;
            die "init.rc: wrong early-init header position\n" if $insert_at > $apex;
            substr($data, $insert_at, 0, $INIT_BLOCK);
            $modified = 1;
        }
        $seen{'init.rc'} = 1;
    } elsif ($full eq 'init.environ.rc') {
        if ((my $idx = index($data, $ENV_APPEND)) >= 0) {
            substr($data, $idx, length($ENV_APPEND), '');
            $modified = 1;
        }
        $seen{'init.environ.rc'} = 1;
    } elsif ($full eq 'system/etc/cgroups.json') {
        if ($data =~ /"MaxActivationDepth"\s*:\s*3/) {
            my $n = ($data =~ s/"MaxActivationDepth"\s*:\s*3/"MaxActivationDepth": 0/g);
            die "cgroups.json: expected 1 MaxActivationDepth=3, got $n\n" unless $n == 1;
            $modified = 1;
        } elsif ($data !~ /"MaxActivationDepth"\s*:\s*0/) {
            die "cgroups.json: unknown MaxActivationDepth state\n";
        }
        $seen{'cgroups.json'} = 1;
    } elsif ($full eq 'system/etc/init/keystore2.rc') {
        if ($data =~ /rlimit memlock unlimited unlimited/) {
            my $n = ($data =~ s/rlimit memlock unlimited unlimited/rlimit memlock 8388608 8388608/g);
            die "keystore2.rc: expected 1 unlimited memlock, got $n\n" unless $n == 1;
            $modified = 1;
        } elsif ($data !~ /rlimit memlock 8388608 8388608/) {
            die "keystore2.rc: unknown memlock state\n";
        }
        $seen{'keystore2.rc'} = 1;
    }

    if ($modified) {
        my $newsize = length($data);
        die "size too large\n" if $newsize >= 8**11;
        substr($h, 124, 12) = sprintf("%011o\0", $newsize);
        substr($h, 148, 8) = "        ";
        my @bytes = unpack("C*", $h);
        my $sum = 0;
        $sum += $_ for @bytes;
        substr($h, 148, 8) = sprintf("%06o\0 ", $sum);
        print $h, $data;
        my $newpad = (512 - ($newsize % 512)) % 512;
        print "\0" x $newpad if $newpad;
    } else {
        print $h, $data, $padding;
    }
}
die "missing targets: " . join(",", grep { !$seen{$_} } qw(init.rc init.environ.rc cgroups.json keystore2.rc)) . "\n"
    unless $seen{'init.rc'} && $seen{'init.environ.rc'} && $seen{'cgroups.json'} && $seen{'keystore2.rc'};
