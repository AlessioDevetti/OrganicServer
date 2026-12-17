#!/usr/bin/env perl
# ======================================================================
# OrganicServer — network_policy_analyzer.pl
#
# Analyzer strutturato (JSON) per check-network-policy.sh.
# Il YAML viene convertito in JSON da python3+PyYAML oppure da yq
# (mikefarah v4); qui si analizza l'albero già risolto (anchor/alias,
# flow syntax, apici e stringhe multilinea gestiti dal parser YAML).
# Richiede solo JSON::PP (modulo core Perl, disponibile su Debian).
#
# Modalità:
#   --mode policy <policy.json>
#   --mode compose --policy-tsv <file> <orig.yml> <compose.json> ...
# ======================================================================
use strict;
use warnings;
use JSON::PP qw(decode_json);
use File::Basename qw(basename dirname);

my $mode = "";
my $policy_tsv = "";
my @pairs = ();

while (@ARGV) {
    my $arg = shift @ARGV;
    if ($arg eq "--mode") {
        die "network_policy_analyzer: --mode richiede un valore\n" unless @ARGV;
        $mode = shift @ARGV;
    } elsif ($arg eq "--policy-tsv") {
        die "network_policy_analyzer: --policy-tsv richiede un file\n" unless @ARGV;
        $policy_tsv = shift @ARGV;
    } elsif ($arg eq "-h" || $arg eq "--help") {
        print "usage: network_policy_analyzer.pl --mode policy <file.json> | --mode compose --policy-tsv <file> <orig> <json> [...]\n";
        exit 0;
    } else {
        push @pairs, $arg;
    }
}

sub slurp {
    my ($file) = @_;
    open my $fh, '<:encoding(UTF-8)', $file
        or die "network_policy_analyzer: impossibile leggere $file: $!\n";
    local $/;
    my $content = <$fh>;
    close $fh;
    return defined $content ? $content : '';
}

sub load_json {
    my ($file) = @_;
    my $content = slurp($file);
    my $data = eval { decode_json($content) };
    if ($@) {
        die "network_policy_analyzer: JSON non valido in $file: $@\n";
    }
    return $data;
}

sub sval {
    my ($v) = @_;
    return '' unless defined $v;
    return "$v" unless ref $v;
    return $v ? '1' : '0' if ref($v) =~ /Boolean/;
    return '';
}

sub truthy {
    my ($v) = @_;
    return 0 unless defined $v;
    return $v ? 1 : 0 if ref $v;
    my $s = lc(sval($v));
    return ($s =~ /^(true|yes|on|1)$/) ? 1 : 0;
}

sub trim {
    my ($s) = @_;
    $s = sval($s);
    $s =~ s/^\s+|\s+$//g;
    return $s;
}

sub unquote {
    my ($s) = @_;
    $s = trim($s);
    if ($s =~ /^"(.*)"$/s || $s =~ /^'(.*)'$/s) {
        return $1;
    }
    return $s;
}

sub has_ipv4 {
    my ($s) = @_;
    return 0 unless defined $s;
    return ($s =~ /(?<![0-9])(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?![0-9])/) ? 1 : 0;
}

sub critical_host_path {
    my ($p) = @_;
    $p = trim($p);
    return "" if $p eq '';
    $p =~ s#\\/#/#g;
    $p =~ s#//+#/#g;
    $p =~ s#/$## unless $p eq '/';
    if ($p eq '/var/run/docker.sock' || $p eq '/run/docker.sock' || $p =~ m#/docker\.sock$#) {
        return 'docker.sock';
    }
    return 'root filesystem' if $p eq '/';
    for my $base ('/etc', '/proc', '/sys', '/boot') {
        return $base if $p eq $base || index($p, "$base/") == 0;
    }
    return '';
}

if ($mode eq 'policy') {
    die "network_policy_analyzer: --mode policy richiede un file JSON\n" unless @pairs >= 1;
    my $data = load_json($pairs[0]);
    die "network_policy_analyzer: la policy deve essere una mappa YAML\n" unless ref($data) eq 'HASH';
    my $default = exists $data->{default_stack} ? sval($data->{default_stack}) : '';
    print "DEFAULT\t$default\n";
    my $exceptions = $data->{exceptions};
    if (ref($exceptions) eq 'ARRAY') {
        for my $item (@$exceptions) {
            next unless ref($item) eq 'HASH';
            my @vals;
            for my $key (qw(service stack scope approved_by reason review_after)) {
                my $v = sval($item->{$key});
                $v =~ s/[\t\r\n]+/ /g;
                push @vals, $v;
            }
            print "EXC\t", join("\t", @vals), "\n";
        }
    }
    exit 0;
}

if ($mode ne 'compose') {
    die "network_policy_analyzer: --mode richiesto (policy|compose)\n";
}

my (%ex_has, %ex_scope, %ex_review, %ex_expired);
if ($policy_tsv ne '') {
    open my $pf, '<:encoding(UTF-8)', $policy_tsv
        or die "network_policy_analyzer: impossibile leggere $policy_tsv: $!\n";
    while (my $line = <$pf>) {
        $line =~ s/\r?\n$//;
        next if $line eq '';
        my @a = split(/\t/, $line, -1);
        next if @a < 7;
        my ($svc, $stack, $scope, $approved, $reason, $review, $status) = @a[0 .. 6];
        next if $svc eq '';
        if ($status eq 'VALID') {
            $ex_has{$svc} = 1;
            $ex_scope{$svc} = $scope if (!exists $ex_scope{$svc} || $ex_scope{$svc} ne 'ingress-and-egress');
            $ex_review{$svc} = $review;
        } elsif ($status eq 'EXPIRED') {
            $ex_expired{$svc} = 1;
            $ex_review{$svc} = $review if !exists $ex_review{$svc};
        }
    }
    close $pf;
}

die "network_policy_analyzer: compose mode richiede coppie <orig> <json>\n" if (@pairs % 2) != 0;

sub emit_violations {
    my ($service, $stack_name, $list) = @_;
    for my $v (@$list) {
        my ($kind, $loc, $msg) = @$v;
        $kind //= '';
        $loc //= '';
        $msg //= '';
        my $target = (defined $service && $service ne '') ? $service : (($stack_name // '') ne '' ? $stack_name : '*');
        my $svc_label = (defined $service && $service ne '') ? $service : ($stack_name // '');
        if ($kind eq 'hard') {
            print "VIOLATION|$loc|service=$svc_label|hardening/isolamento host vietato (richiede approvazione umana su file protetto)|$msg\n";
            next;
        }
        if ($ex_has{$target}) {
            my $scope = $ex_scope{$target} // '';
            my $allowed = 0;
            $allowed = 1 if $scope eq 'ingress-and-egress';
            $allowed = 1 if $scope eq 'egress-only' && $kind ne 'ingress';
            if ($allowed) {
                print "ALLOWED|$loc|service=$target|scope=$scope|review_after=", ($ex_review{$target} // ''), "|$msg\n";
                next;
            }
            if ($kind eq 'ingress' && $scope eq 'egress-only') {
                print "VIOLATION|$loc|service=$target|eccezione egress-only non copre ingresso IPv4|$msg\n";
                next;
            }
        }
        if ($ex_expired{$target}) {
            print "VIOLATION|$loc|service=$target|eccezione scaduta (review_after=", ($ex_review{$target} // ''), ")|$msg\n";
            next;
        }
        print "VIOLATION|$loc|service=$svc_label|nessuna eccezione dual-stack approvata sul branch base|$msg\n";
    }
}

my %broad_caps = map { $_ => 1 } qw(ALL SYS_ADMIN NET_ADMIN SYS_PTRACE SYS_MODULE);

for (my $i = 0; $i < @pairs; $i += 2) {
    my $orig = $pairs[$i];
    my $json = $pairs[$i + 1];
    my $data = load_json($json);
    die "network_policy_analyzer: $orig non è una mappa Compose valida\n" unless ref($data) eq 'HASH';

    my $stack_name = sval($data->{name});
    if ($stack_name eq '') {
        $stack_name = basename(dirname($orig));
    }

    my $services = ref($data->{services}) eq 'HASH' ? $data->{services} : {};
    for my $svc (sort keys %$services) {
        my $cfg = $services->{$svc};
        next unless ref($cfg) eq 'HASH';
        my @violations;
        my $base = "$orig:services.$svc";

        for my $key (qw(network_mode pid ipc uts)) {
            my $val = $cfg->{$key};
            if (defined $val && !ref($val) && lc(trim($val)) eq 'host') {
                push @violations, ['hard', "$base.$key", "$key: host vietato (bypass isolamento host; richiede approvazione umana su file protetto)"];
            }
        }

        if (truthy($cfg->{privileged})) {
            push @violations, ['hard', "$base.privileged", "privileged: true vietato (richiede approvazione umana su file protetto)"];
        }

        my @caps;
        my $cap_add = $cfg->{cap_add};
        if (ref($cap_add) eq 'ARRAY') {
            @caps = map { sval($_) } @$cap_add;
        } elsif (defined $cap_add && !ref($cap_add)) {
            @caps = split(/,/, sval($cap_add));
        }
        for my $cap (@caps) {
            my $normalized = uc(trim($cap));
            $normalized =~ s/^CAP_//;
            if ($broad_caps{$normalized}) {
                push @violations, ['hard', "$base.cap_add", "cap_add largo vietato: " . trim($cap) . " (richiede approvazione umana su file protetto)"];
            }
        }

        my $volumes = $cfg->{volumes};
        if (ref($volumes) eq 'ARRAY') {
            my $idx = 0;
            for my $vol (@$volumes) {
                $idx++;
                my $src = '';
                if (ref($vol) eq 'HASH') {
                    $src = sval($vol->{source});
                    $src = sval($vol->{src}) if $src eq '';
                } elsif (!ref($vol)) {
                    my $entry = sval($vol);
                    my @parts = split(/:/, $entry, 3);
                    $src = defined $parts[0] ? $parts[0] : '';
                } else {
                    next;
                }
                $src = trim($src);
                my $critical = critical_host_path($src);
                if ($critical ne '') {
                    push @violations, ['hard', "$base.volumes[$idx]", "bind-mount critico host vietato: $src ($critical)"];
                }
            }
        }

        my $service_nets = $cfg->{networks};
        if (ref($service_nets) eq 'HASH') {
            for my $net (sort keys %$service_nets) {
                my $ncfg = $service_nets->{$net};
                if (ref($ncfg) eq 'HASH' && exists $ncfg->{ipv4_address}) {
                    push @violations, ['network', "$base.networks.$net.ipv4_address", "ipv4_address vietato in ipv6-only: " . sval($ncfg->{ipv4_address})];
                }
            }
        }

        my $ports = $cfg->{ports};
        if (ref($ports) eq 'ARRAY') {
            my $pidx = 0;
            for my $port (@$ports) {
                $pidx++;
                my $ploc = "$base.ports[$pidx]";
                if (ref($port) eq 'HASH') {
                    my $host_ip = exists $port->{host_ip} ? trim($port->{host_ip}) : '';
                    if ($host_ip eq '') {
                        push @violations, ['ingress', $ploc, "porta pubblicata senza host_ip IPv6 esplicito [::] (IPv4 implicito)"];
                    } elsif (has_ipv4($host_ip) || $host_ip eq '0.0.0.0') {
                        push @violations, ['ingress', $ploc, "host_ip IPv4: $host_ip"];
                    } elsif ($host_ip !~ /:/) {
                        push @violations, ['ingress', $ploc, "host_ip non IPv6 esplicito: $host_ip"];
                    }
                } else {
                    my $entry = unquote(sval($port));
                    next if $entry eq '';
                    if ($entry =~ /^\[::\]/ || $entry =~ /^:::/) {
                        next;
                    }
                    if (has_ipv4($entry) || $entry =~ /0\.0\.0\.0/) {
                        push @violations, ['ingress', $ploc, "binding porta IPv4: $entry"];
                    } elsif ($entry =~ /:/ || $entry =~ /^[0-9]+$/) {
                        push @violations, ['ingress', $ploc, "porta pubblicata senza [::] esplicito (IPv4 implicito): $entry"];
                    }
                }
            }
        }

        emit_violations($svc, $stack_name, \@violations) if @violations;
    }

    my @top_violations;
    my $top_nets = $data->{networks};
    if (ref($top_nets) eq 'HASH') {
        for my $net (sort keys %$top_nets) {
            my $nd = $top_nets->{$net};
            next unless ref($nd) eq 'HASH';
            my $base = "$orig:networks.$net";
            if (truthy($nd->{enable_ipv4})) {
                push @top_violations, ['network', "$base.enable_ipv4", "enable_ipv4: true in ipv6-only"];
            }
            if (ref($nd->{driver_opts}) eq 'HASH') {
                for my $opt (sort keys %{$nd->{driver_opts}}) {
                    my $opt_lc = lc($opt);
                    my $val = $nd->{driver_opts}{$opt};
                    if ($opt_lc =~ /enable_ipv4/ && truthy($val)) {
                        push @top_violations, ['network', "$base.driver_opts.$opt", "opzione IPv4 attiva: $opt"];
                    }
                    if ($opt_lc =~ /enable_ip_masquerade/ && truthy($val)) {
                        push @top_violations, ['network', "$base.driver_opts.$opt", "masquerade/NAT IPv4 attivo: $opt"];
                    }
                    if ($opt_lc =~ /gateway_mode_ipv6/) {
                        my $gmode = lc(trim(sval($val)));
                        # routed è la modalità ammessa per edge; nat (NAT66) vietato.
                        if ($gmode eq 'nat') {
                            push @top_violations, ['network', "$base.driver_opts.$opt", "NAT66/gateway_mode_ipv6 nat non ammesso (usare routed)"];
                        }
                    }
                }
            }
            if (exists $nd->{ipv4_address}) {
                push @top_violations, ['network', "$base.ipv4_address", "ipv4_address vietato in ipv6-only: " . sval($nd->{ipv4_address})];
            }
            my $ipam = $nd->{ipam};
            if (ref($ipam) eq 'HASH' && ref($ipam->{config}) eq 'ARRAY') {
                my $cidx = 0;
                for my $cfg (@{$ipam->{config}}) {
                    $cidx++;
                    next unless ref($cfg) eq 'HASH';
                    for my $key (qw(subnet gateway ip_range host_bind base)) {
                        next unless exists $cfg->{$key};
                        my $val = sval($cfg->{$key});
                        if (has_ipv4($val)) {
                            push @top_violations, ['network', "$base.ipam.config[$cidx].$key", "subnet/gateway IPv4 in ipv6-only: $val"];
                        }
                    }
                }
            }
        }
    }
    emit_violations('', $stack_name, \@top_violations) if @top_violations;
}
exit 0;
