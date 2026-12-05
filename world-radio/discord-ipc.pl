#!/usr/bin/env perl
# discord-ipc.pl
# Discord IPC bridge for World Radio's opt-in Rich Presence.
#
# Luau has no socket API, so this script only holds the connection to the
# local Discord client. All the logic (station, song, covers, pause state)
# lives in sync.luau, which writes a ready-made activity to
# <data dir>/discord-rpc.txt:
#
#   line 1: heartbeat counter (changes at least every 10 seconds)
#   line 2: Discord application ID
#   line 3: activity JSON, or empty to clear the presence
#
# The script exits, which makes Discord drop the presence, when the file is
# removed (option turned off), the heartbeat stops (Noctalia quit), or there
# has been nothing to show for a while. Core Perl modules only.

use strict;
use warnings;
use IO::Select;
use IO::Socket::UNIX;
use Socket qw(SOCK_STREAM);

my $dir = shift @ARGV or die "usage: discord-ipc.pl <plugin data dir>\n";
my $control = "$dir/discord-rpc.txt";

my $POLL_SECONDS = 2;
my $STALE_SECONDS = 30;
my $IDLE_SECONDS = 30;
my $RETRY_SECONDS = 15;
my $REPLY_TIMEOUT = 5;

$SIG{PIPE} = 'IGNORE';
$SIG{TERM} = $SIG{INT} = sub { exit 0 };

sub log_msg { print STDERR "world-radio discord: @_\n" }

sub read_control {
  open(my $fh, '<:raw', $control) or return;
  my @lines;
  for (1 .. 3) {
    my $line = <$fh>;
    $line = '' unless defined $line;
    $line =~ s/[\r\n]+\z//;
    push @lines, $line;
  }
  close $fh;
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
my ($beat, $beat_at, $idle_since, $last_try) = (undef, time, time, 0);

while (1) {
  my ($heartbeat, $client_id, $activity) = read_control();
  last unless defined $heartbeat && $client_id =~ /^\d+\z/;

  if (!defined $beat || $heartbeat ne $beat) {
    ($beat, $beat_at) = ($heartbeat, time);
  } elsif (time - $beat_at > $STALE_SECONDS) {
    last;
  }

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
