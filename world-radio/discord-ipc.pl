#!/usr/bin/env perl
# discord-ipc.pl
# Discord IPC bridge for World Radio's opt-in Rich Presence.
#
# Luau has no socket API, so this script only holds the connection to the
# local Discord client. All the logic (station, song, covers, pause state)
# lives in sync.luau, which writes a ready-made activity to a small file in
# $XDG_RUNTIME_DIR (tmpfs, so nothing touches the disk), only when it changes:
#
#   line 1: Discord application ID
#   line 2: activity JSON, or empty to clear the presence
#
# The script exits, which makes Discord drop the presence, when the file is
# removed (option turned off), Noctalia is gone, or there has been nothing to
# show for a while. Core Perl modules only.

use strict;
use warnings;
use IO::Select;
use IO::Socket::UNIX;
use Socket qw(SOCK_STREAM);

my $control = shift @ARGV or die "usage: discord-ipc.pl <control file>\n";

my $POLL_SECONDS = 2;
my $IDLE_SECONDS = 30;
my $RETRY_SECONDS = 15;
my $REPLY_TIMEOUT = 5;

$SIG{PIPE} = 'IGNORE';
$SIG{TERM} = $SIG{INT} = sub { exit 0 };

sub log_msg { print STDERR "world-radio discord: @_\n" }

# PID of this user's Noctalia, so the script can exit with it. The helper is
# detached (its parent is init), so it cannot just watch its parent.
sub find_noctalia {
  opendir(my $dh, '/proc') or return undef;
  for my $pid (grep { /^\d+\z/ } readdir $dh) {
    my @st = stat "/proc/$pid";
    next unless @st && $st[4] == $<;
    open(my $fh, '<', "/proc/$pid/comm") or next;
    my $comm = <$fh> // '';
    close $fh;
    chomp $comm;
    return $pid if $comm eq 'noctalia';
  }
  return undef;
}

my ($control_mtime, @control_lines) = (-1);

# Re-reads the file only when its mtime changed; () when it is gone.
sub read_control {
  my @st = stat $control;
  return unless @st;
  return @control_lines if $st[9] == $control_mtime && @control_lines;
  open(my $fh, '<:raw', $control) or return;
  my @lines;
  for (1 .. 2) {
    my $line = <$fh>;
    $line = '' unless defined $line;
    $line =~ s/[\r\n]+\z//;
    push @lines, $line;
  }
  close $fh;
  ($control_mtime, @control_lines) = ($st[9], @lines);
  return @lines;
}

sub socket_candidates {
  my @bases = grep { defined && length } (@ENV{qw(XDG_RUNTIME_DIR TMPDIR TMP TEMP)}, "/run/user/$<", '/tmp');
  my @subdirs = ('', 'app/com.discordapp.Discord', 'app/dev.vencord.Vesktop', 'snap.discord',
    '.flatpak/dev.vencord.Vesktop/xdg-run');
  my (%seen, @found);
  for my $base (@bases) {
    for my $sub (@subdirs) {
      for my $i (0 .. 9) {
        my $path = join('/', grep { length } $base, $sub) . "/discord-ipc-$i";
        push @found, $path if -S $path && !$seen{$path}++;
      }
    }
  }
  return @found;
}

sub send_frame {
  my ($sock, $op, $json) = @_;
  my $data = pack('VV', $op, length $json) . $json;
  while (length $data) {
    my $n = syswrite($sock, $data);
    return 0 unless defined $n && $n > 0;
    substr($data, 0, $n) = '';
  }
  return 1;
}

sub read_exact {
  my ($sock, $n) = @_;
  my $sel = IO::Select->new($sock);
  my $buf = '';
  while (length $buf < $n) {
    return undef unless $sel->can_read($REPLY_TIMEOUT);
    my $r = sysread($sock, $buf, $n - length $buf, length $buf);
    return undef unless $r;
  }
  return $buf;
}

# Returns (op, json body), or an empty list when the connection failed.
sub recv_frame {
  my ($sock) = @_;
  my $header = read_exact($sock, 8);
  return unless defined $header;
  my ($op, $len) = unpack('VV', $header);
  my $body = $len ? read_exact($sock, $len) : '';
  return unless defined $body;
  return ($op, $body);
}

sub connect_discord {
  my ($client_id) = @_;
  for my $path (socket_candidates()) {
    my $sock = IO::Socket::UNIX->new(Type => SOCK_STREAM, Peer => $path) or next;
    if (send_frame($sock, 0, qq({"v":1,"client_id":"$client_id"}))) {
      my ($op, $body) = recv_frame($sock);
      return $sock if defined $op && $op == 1 && $body =~ /"evt"\s*:\s*"READY"/;
      log_msg("handshake refused on $path: " . ($body // 'no reply'));
    }
    close $sock;
  }
  return undef;
}

my $nonce = 0;

# False when the connection is gone; Discord-side errors are only logged.
sub set_activity {
  my ($sock, $activity) = @_;
  $nonce++;
  my $payload = '{"cmd":"SET_ACTIVITY","args":{"pid":' . $$ . ',"activity":'
    . ($activity eq '' ? 'null' : $activity) . qq(},"nonce":"$nonce"});
  return 0 unless send_frame($sock, 1, $payload);
  my ($op, $body) = recv_frame($sock);
  return 0 unless defined $op && $op != 2;
  log_msg("SET_ACTIVITY error: $body") if $body =~ /"evt"\s*:\s*"ERROR"/;
  return 1;
}

my ($sock, $sock_client, $sent) = (undef, '', undef);
my ($idle_since, $last_try) = (time, 0);
my $noctalia = find_noctalia();

while (1) {
  last if defined $noctalia && !kill(0, $noctalia);
  my ($client_id, $activity) = read_control();
  last unless defined $client_id && $client_id =~ /^\d+\z/;

  $activity = '' unless $activity =~ /^\{/;
  if ($activity eq '') {
    last if time - $idle_since > $IDLE_SECONDS;
  } else {
    $idle_since = time;
  }

  # Notice Discord closing the connection even while nothing changes.
  if ($sock && IO::Select->new($sock)->can_read(0)) {
    my $r = sysread($sock, my $junk, 65536);
    if (!$r) {
      close $sock;
      ($sock, $sent) = (undef, undef);
    }
  }
  if ($sock && $sock_client ne $client_id) {
    close $sock;
    ($sock, $sent) = (undef, undef);
  }

  if (!defined $sent || $activity ne $sent) {
    if (!$sock && $activity ne '' && time - $last_try >= $RETRY_SECONDS) {
      $last_try = time;
      $sock = connect_discord($client_id);
      $sock_client = $client_id;
    }
    if ($sock) {
      if (set_activity($sock, $activity)) {
        $sent = $activity;
      } else {
        log_msg('lost the connection to Discord');
        close $sock;
        ($sock, $sent) = (undef, undef);
      }
    } elsif ($activity eq '') {
      $sent = '';
    }
  }

  sleep $POLL_SECONDS;
}

close $sock if $sock;
exit 0;
