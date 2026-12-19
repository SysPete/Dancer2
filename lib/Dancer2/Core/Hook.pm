package Dancer2::Core::Hook;
# ABSTRACT: Manipulate hooks with Dancer2

use Moo;
use Dancer2::Core::Types;
use Carp;
use Sub::Util qw/ set_subname subname /;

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

# The text of the last message this class built from a thrown value, and
# that value. Dying with a string is the only way to hand the message up the
# stack, so the caller that catches it asks for the original by message. The
# text is recorded without the location Carp adds, and a caught message
# matches if it starts with that text: a $SIG{__DIE__} handler such as
# Carp::Always or Devel::Confess replaces the location with its own and a
# stack trace. A hook failure caught outside any request keeps its record
# until the next cleanup or lookup.
my ( $recorded_text, $recorded_original );

sub _record_exception {
    my ( $text, $original ) = @_;
    ( $recorded_text, $recorded_original ) = ( $text, $original );
    return;
}

# Never compare a reference: its overloaded eq may die or lie.
sub _resolve_exception {
    my ($raw) = @_;
    my $value = $raw;
    $value = $recorded_original
      if defined $recorded_text
      && !ref $raw
      && defined $raw
      && index( $raw, $recorded_text ) == 0;
    _clear_exception();
    return $value;
}

sub _clear_exception {
    ( $recorded_text, $recorded_original ) = ();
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
