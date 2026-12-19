use strict;
use warnings;

# An around modifier on response_internal_error that passes only the
# error on must still let on_route_exception see a hook's object. The
# modifier affects every app in the process, hence a file of its own.

use Test::More;
use Plack::Test;
use HTTP::Request::Common;
use Scalar::Util qw(refaddr);
use Class::Method::Modifiers qw(install_modifier);

{
    package My::Exception;
    use overload '""' => sub { 'My::Exception' }, fallback => 1;
    sub new { bless {}, shift }
}

my $obj = My::Exception->new;
my %seen;

install_modifier(
    'Dancer2::Core::App', 'around', 'response_internal_error',
    sub {
        my ( $orig, $self, $error ) = @_;
        return $orig->( $self, $error );
    }
);

{
    package App::Around;
    use Dancer2;
    set logger => 'capture';

    hook before => sub { die $obj };
    hook on_route_exception =>
      sub { $seen{current} = $_[0]->current_exception };

    get '/' => sub {'route ran'};
}

my $res = Plack::Test->create( App::Around->to_app )->request( GET '/' );
is $res->code, 500, 'a 500 response';
ok ref $seen{current}, 'current_exception is a reference';
is refaddr( $seen{current} ), refaddr($obj), 'the before hook\'s object';

done_testing;
