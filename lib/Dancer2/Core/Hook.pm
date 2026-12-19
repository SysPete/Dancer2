package Dancer2::Core::Hook;
# ABSTRACT: Manipulate hooks with Dancer2

use Moo;
use Dancer2::Core::Types;
use Carp;
use Sub::Util qw/ set_subname subname /;
use Hash::Util::FieldHash qw/ fieldhash /;

has name => (
    is       => 'rw',
    isa      => Str,
    required => 1,
    coerce   => sub {
        my ($hook_name) = @_;

        # XXX at the moment, we have a filer position named "before_template".
        # this one is renamed "before_template_render", so we need to alias it.
        # maybe we need to deprecate 'before_template' to enforce the use
        # of 'hook before_template_render => sub {}' ?
        $hook_name = 'before_template_render'
          if $hook_name eq 'before_template';
        return $hook_name;
    },
);

has code => (
    is       => 'ro',
    isa      => CodeRef,
    required => 1,
    coerce   => sub {
        my ($hook) = @_;
        set_subname subname($hook) => sub {
            my $res = eval { $hook->(@_) };
            if ($@) {
                my $raw = $@;

                # Same text croak would give. The record lets
                # on_hook_exception and on_route_exception get the original
                # object back, and a nested hook's original passes through.
                my $text = "Hook error: $raw";
                _record_exception( $text, _resolve_exception($raw) );
                die Carp::shortmess($text);
            }
            return $res;
        };
    },
);

# For each request in flight: the text of the last message this class built
# from a thrown value, and that value. Dying with a string is the only way
# to hand the message up the stack, so the caller that catches it asks for
# the original by message. The text is recorded without the location Carp
# adds, and a caught message matches if it starts with that text: a
# $SIG{__DIE__} handler such as Carp::Always or Devel::Confess replaces the
# location with its own and a stack trace.
#
# The record is kept per request, in a field hash keyed by the request
# object, because it must never outlive the request that made it: an
# exception object can hold a transaction guard, a lock or a handle, and
# whatever its DESTROY releases would be released late. A field hash
# deletes an entry when its key object is destroyed, so the record goes
# with its request on every path, including those that never reach
# App::cleanup, such as a delayed response's callback, which runs after
# dispatch has cleaned up. It also keeps its keys right when a thread is
# cloned, which a hash keyed by refaddr would not; Windows emulates fork
# with threads. Hash::Util::FieldHash is core Perl.
#
# Where no request is in scope, such as an event loop callback the app set
# up itself, nothing is recorded: the caller then gets the message rather
# than the original, which is better than keeping the original alive with
# nothing to free it.
#
# $Dancer2::Core::Route::REQUEST is the request in flight: App's
# execute_hook, Route's execute, App's _dispatch_route and a delayed
# response's callback each set it locally to the app's request.
fieldhash my %recorded;

sub _record_exception {
    my ( $text, $original ) = @_;
    my $request = $Dancer2::Core::Route::REQUEST or return;
    $recorded{$request} = [ $text, $original ];
    return;
}

# Never compare a reference: its overloaded eq may die or lie.
sub _resolve_exception {
    my ($raw) = @_;
    my $request = $Dancer2::Core::Route::REQUEST or return $raw;
    my $record  = delete $recorded{$request} or return $raw;
    my ( $text, $original ) = @{$record};
    return $original
      if !ref $raw
      && defined $raw
      && index( $raw, $text ) == 0;
    return $raw;
}

# Frees a record nobody resolved as soon as its request is finished with,
# rather than when the request object is destroyed, which may be later.
sub _clear_exception {
    my ($request) = @_;
    delete $recorded{$request} if $request;
    return;
}

1;

__END__

=head1 SYNOPSIS

  # inside a plugin
  use Dancer2::Core::Hook;
  Dancer2::Core::Hook->register_hooks_name(qw/before_auth after_auth/);

=method register_hook ($hook_name, $code)

    hook 'before' => sub {...};

Attaches a hook at some point.

=method register_hooks_name

Add a new hook name, so application developers can insert some code at this point.

    package My::Dancer2::Plugin;
    Dancer2::Core::Hook->instance->register_hooks_name(qw/before_auth after_auth/);

=head2 hook_is_registered

Test if a hook with this name has already been registered.

=method execute_hook

Execute a hook

=method get_hooks_for

Returns the list of coderef registered for a given position

=cut
