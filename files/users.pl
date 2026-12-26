# Add-only wrapper around NixOS's update-users-groups.pl.  /etc/passwd, group and
# shadow are shared by every stratum, so the original script only ever sees
# copies of them, and only new entries are carried back.
use strict;
use warnings;
use File::Slurp;
use File::Temp qw(tempdir);
use JSON;

my ($script, $specFile) = @ARGV;
my $dry = ($ENV{NIXOS_ACTION} // "") eq "dry-activate";
my @files = qw(passwd group shadow subuid subgid);

sub lines { -e $_[0] ? grep({ /\S/ } read_file($_[0], { binmode => ":utf8" })) : () }
sub field { my @f = split /:/, $_[0], -1; chomp @f; return $f[$_[1]] // "" }
sub names { map { field($_, 0) => 1 } @_ }

my %old = map { $_ => [ lines("/etc/$_") ] } @files;
die "refusing to run: /etc/passwd or /etc/group is empty\n" unless @{ $old{passwd} } && @{ $old{group} };
my %haveUser = names(@{ $old{passwd} });
my %haveGroup = names(@{ $old{group} });
my %uidTaken = map { field($_, 2) => 1 } @{ $old{passwd} };
my %gidTaken = map { field($_, 2) => 1 } @{ $old{group} };

my $spec = decode_json(read_file($specFile));
$spec->{mutableUsers} = JSON::true;
my @users = grep { !$haveUser{ $_->{name} } } @{ $spec->{users} };
my %newUser = map { $_->{name} => 1 } @users;
for my $u (@users) {
    delete $u->{uid} if defined $u->{uid} && $uidTaken{ $u->{uid} };
    # /run/current-system/... only resolves inside this stratum.
    $u->{shell} =~ s{^.*/}{/bedrock/cross/bin/} if defined $u->{shell};
}
my (@groups, %join);
for my $g (@{ $spec->{groups} }) {
    if ($haveGroup{ $g->{name} }) {
        for my $m (@{ $g->{members} }) {
            if ($newUser{$m}) { push @{ $join{ $g->{name} } }, $m }
            elsif ($haveUser{$m} && !grep({ $_ eq $m } split /,/, field((grep { field($_, 0) eq $g->{name} } @{ $old{group} })[0], 3))) {
                warn "warning: not adding existing user '$m' to existing group '$g->{name}'; use usermod -aG\n";
            }
        }
        next;
    }
    delete $g->{gid} if defined $g->{gid} && $gidTaken{ $g->{gid} };
    push @groups, $g;
}
$spec->{users} = \@users;
$spec->{groups} = \@groups;

my $tmp = tempdir(CLEANUP => 1);
for my $f (@files) {
    write_file("$tmp/$f", { binmode => ":utf8", perms => 0600 }, @{ $old{$f} }) if -e "/etc/$f";
}
write_file("$tmp/spec.json", { perms => 0600 }, encode_json($spec));
my $code = read_file($script);
$code =~ s{"/etc/(passwd|group|shadow|subuid|subgid)"}{"$tmp/$1"}g;
die "refusing to run: update-users-groups.pl touches /etc in a way this wrapper does not know\n"
    if $code =~ m{["']/etc/};
write_file("$tmp/update.pl", $code);
unlink "/var/lib/nixos/declarative-users", "/var/lib/nixos/declarative-groups" unless $dry;
system($^X, "-w", "$tmp/update.pl", "$tmp/spec.json") == 0 or die "update-users-groups.pl failed\n";
exit 0 if $dry;

sub append {
    my ($path, $mode, @add) = @_;
    return unless @add;
    my $old = -e $path ? read_file($path, { binmode => ":utf8" }) : "";
    unshift @add, "\n" if length $old && $old !~ /\n\z/;
    my $umask = umask(0777 & ~$mode);
    open my $fh, ">>:utf8", $path or die "$path: $!\n";
    print $fh @add;
    close $fh or die "$path: $!\n";
    umask $umask;
}

# Add new users to groups that already existed.
if (%join) {
    my @out = @{ $old{group} };
    for (@out) {
        chomp;
        my @f = split /:/, $_, -1;
        my $add = $join{ $f[0] // "" };
        $f[3] = join ",", grep({ length } split /,/, $f[3] // ""), @$add if $add;
        $_ = join(":", @f) . "\n";
    }
    write_file("/etc/group+", { binmode => ":utf8", perms => 0644 }, @out) or die;
    chmod 0644, "/etc/group+";
    rename "/etc/group+", "/etc/group" or die "/etc/group: $!\n";
}

append("/etc/group", 0644, grep { !$haveGroup{ field($_, 0) } } lines("$tmp/group"));
my %hasShadow = names(@{ $old{shadow} });
append("/etc/shadow", 0600, grep { $newUser{ field($_, 0) } && !$hasShadow{ field($_, 0) } } lines("$tmp/shadow"));
append("/etc/passwd", 0644, grep { !$haveUser{ field($_, 0) } } lines("$tmp/passwd"));
for my $f (qw(subuid subgid)) {
    my %have = names(@{ $old{$f} });
    append("/etc/$f", 0644, grep { !$have{ field($_, 0) } } lines("$tmp/$f"));
}
